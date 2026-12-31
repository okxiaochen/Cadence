import { AppIntentManager, AppIntentProtocol, Widget } from "scripting"
import { setDone } from "./cadence"

/// A press on a task's circle.
export const TickIntent = AppIntentManager.register({
  name: "TickIntent",
  protocol: AppIntentProtocol.AppIntent,
  perform: async ({ id, done }: { id: string; done: boolean }) => {
    await setDone(id, done)
    Widget.reloadAll()
  },
})
