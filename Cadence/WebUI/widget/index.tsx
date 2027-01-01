import { Button, List, Navigation, NavigationStack, Script, Section, Text, Widget, useState } from "scripting"
import { connect, forget, server, tidy } from "./cadence"

/// What the page passed along, if it was the page that opened this.
function handed(): { address: string; code: string } | null {
  const { server: where, code } = Script.queryParameters ?? {}
  const address = typeof where === "string" ? tidy(where) : null
  return address && typeof code === "string" && code ? { address, code } : null
}

function Page({ offer, first }: { offer: { address: string; code: string } | null; first: string | null }) {
  const dismiss = Navigation.useDismiss()
  const [connected, setConnected] = useState(server())
  // Already connected to somewhere else: a link in some page could have opened
  // this, so it asks before it lets go of the one there is.
  const [asking, setAsking] = useState(offer && first === null && server() !== offer.address ? offer : null)
  const [problem, setProblem] = useState(first)

  async function accept() {
    if (!asking) return
    const wrong = await connect(asking.address, asking.code)
    setProblem(wrong)
    setConnected(server())
    setAsking(null)
    Widget.reloadAll()
  }

  return (
    <NavigationStack>
      <List
        navigationTitle="Cadence"
        toolbar={{ cancellationAction: <Button title="Close" action={() => dismiss()} /> }}
      >
        {asking ? (
          <Section footer={<Text>{"It would take the place of " + connected + "."}</Text>}>
            <Button title={"Connect to " + asking.address.slice(8)} action={accept} />
          </Section>
        ) : null}
        <Section
          header={<Text>Server</Text>}
          footer={
            <Text>
              {connected
                ? "Hold the Home Screen, press Edit, add a Scripting widget, then hold it, press Edit Widget and choose Cadence. "
                  + "Its Parameter can say today, or upcoming for the next seven days."
                : "On this phone, open your Cadence in the browser with /widget after its address, and press Connect."}
            </Text>
          }
        >
          <Text>{connected ? "Connected to " + connected.slice(8) : "Not connected"}</Text>
          {problem ? <Text foregroundStyle="systemRed">{problem}</Text> : null}
        </Section>
        {connected ? (
          <Section>
            <Button title="Preview" action={() => { void Widget.preview({ family: "systemMedium" }) }} />
            <Button title="Refresh Widgets" action={() => Widget.reloadAll()} />
            <Button
              title="Disconnect"
              role="destructive"
              action={() => {
                forget()
                setConnected(null)
                Widget.reloadAll()
              }}
            />
          </Section>
        ) : null}
      </List>
    </NavigationStack>
  )
}

async function run() {
  const offer = handed()
  let problem: string | null = null
  if (offer && (!server() || server() === offer.address)) {
    problem = await connect(offer.address, offer.code)
    Widget.reloadAll()
  }
  await Navigation.present({ element: <Page offer={offer} first={problem} /> })
  Script.exit()
}

run()
