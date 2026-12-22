/**
 * R1 — les écrans (texte des WOD, grille) lisent le 1RM par useMyRecords :
 * le hook doit passer par le record exact du libellé (Bench Press, Strict Press).
 */
import React from 'react';
import TestRenderer, { act } from 'react-test-renderer';
import { useMyRecords } from '../hooks/useMyOneRepMax';
import type { OneRepMaxFor } from '../utils/oneRepMaxBase';

const mockProfile = jest.fn();
jest.mock('../lib/supabase', () => ({ supabase: { rpc: async () => mockProfile() } }));

async function lire(): Promise<OneRepMaxFor> {
  let oneRepMaxFor: OneRepMaxFor = () => null;
  const Probe = () => { oneRepMaxFor = useMyRecords().oneRepMaxFor; return null; };
  await act(async () => { TestRenderer.create(<Probe />); });
  return oneRepMaxFor;
}

it('useMyRecords().oneRepMaxFor lit le record exact du libellé', async () => {
  mockProfile.mockResolvedValue({ error: null, data: [{ personal_records: {
    'weightlifting_Bench Press': '100', 'weightlifting_Strict Press': '60', 'weightlifting_Push Press': '80',
  } }] });
  const oneRepMaxFor = await lire();
  expect(oneRepMaxFor('Bench Press')).toEqual({ movement: 'Bench Press', kg: 100 });
  expect(oneRepMaxFor('Strict Press')).toEqual({ movement: 'Strict Press', kg: 60 });
  expect(oneRepMaxFor('Push Press')).toEqual({ movement: 'Push Press', kg: 80 });
});

it('lecture en échec : records inconnus, jamais « Renseigne ton 1RM » ; page Records vide : à renseigner', async () => {
  mockProfile.mockResolvedValue({ data: null, error: { message: 'hors ligne' } });
  expect((await lire())('Bench Press')).toBeNull();
  mockProfile.mockResolvedValue({ error: null, data: [{ personal_records: null }] });
  expect((await lire())('Bench Press')).toEqual({ movement: 'Bench Press', kg: null });
});
