package expo.modules.timerbeeps

import android.util.Log
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition

/** Same API as iOS (#715): schedule(beeps, options) -> Boolean, cancel(). */
class TimerBeepsModule : Module() {
  override fun definition() = ModuleDefinition {
    Name("TimerBeeps")

    Function("schedule") { beeps: List<Any?>, options: Map<String, Any?> ->
      val ctx = appContext.reactContext
      if (ctx == null) {
        Log.e("TimerBeeps", "schedule refused: no context")
        false
      } else {
        BeepPlayer.schedule(ctx, beeps, options)
      }
    }

    Function("cancel") {
      BeepPlayer.cancel()
    }

    OnDestroy {
      BeepPlayer.cancel()
    }
  }
}
