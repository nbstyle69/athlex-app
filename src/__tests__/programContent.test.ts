/** Une séance de programme arrive avec son mode de saisie : sans lui, un texte libre serait mis en forme (nbstyle69/athlex-app#752). */
const mockSelect = jest.fn();
jest.mock('../lib/supabase', () => ({
  supabase: {
    from: (table: string) => {
      const b: Record<string, unknown> = { then: (ok: (v: unknown) => unknown) => Promise.resolve({ data: [{ wod_id: 'w1', program_id: 'p1' }], error: null }).then(ok) };
      for (const m of ['eq', 'in', 'order']) b[m] = () => b;
      b.select = (cols: string) => { mockSelect(table, cols); return b; };
      return b;
    },
  },
}));
import { listProgramWods, listProgramWodsByProgram } from '../services/programContent';

it('text_mode est demandé avec la description', async () => {
  await listProgramWods('p1');
  await listProgramWodsByProgram(['p1']);
  const cols = mockSelect.mock.calls.filter(([t]) => t === 'box_wods').map(([, c]) => c.split(', '));
  expect(cols).toHaveLength(2);
  for (const c of cols) expect(c).toEqual(expect.arrayContaining(['description', 'text_mode']));
});
