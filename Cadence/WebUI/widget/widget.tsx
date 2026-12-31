import {
  AccessoryWidgetBackground, Button, HStack, Image, Link, Spacer, Text, VStack, Widget, ZStack,
} from "scripting"
import { TickIntent } from "./app_intents"
import { Answer, Item, ListName, Loaded, load, server } from "./cadence"

const isSmall = Widget.family === "systemSmall"
const isAccessory = Widget.family.startsWith("accessory")
// Headings are for where there is room; elsewhere a task says its own day.
const hasHeadings = !isSmall && !isAccessory && Widget.family !== "systemMedium"

/// "today" or "upcoming" in the widget's Parameter. Otherwise the small ones,
/// which are a glance, say today, and the others the week.
function chosenList(): ListName {
  const wanted = (Widget.parameter ?? "").trim().toLowerCase()
  if (wanted.startsWith("today") || wanted === "今天") return "today"
  if (wanted.startsWith("upcoming") || wanted === "接下来") return "upcoming"
  return isSmall || isAccessory ? "today" : "upcoming"
}

const ROW = 24
const HEADING = 22
const HEADER = 26
const EDGE = 14

type Line = { heading: string; isLate: boolean } | { item: Item; isLate: boolean }

/// As many lines as fit whole, and never a heading with nothing under it.
function lines(answer: Answer): Line[] {
  let room = Widget.displaySize.height - 2 * EDGE - HEADER
  const out: Line[] = []
  for (const day of answer.days) {
    const heading = hasHeadings ? HEADING : 0
    if (room < heading + ROW) break
    if (hasHeadings) out.push({ heading: day.title, isLate: day.isLate })
    room -= heading
    for (const item of day.items) {
      if (room < ROW) return out
      out.push({ item, isLate: day.isLate })
      room -= ROW
    }
  }
  return out
}

function Heading({ title, isLate }: { title: string; isLate: boolean }) {
  return (
    <HStack frame={{ height: HEADING, alignment: "bottomLeading" }}>
      <Text font={11} fontWeight="semibold" foregroundStyle={isLate ? "systemOrange" : "secondaryLabel"} lineLimit={1}>
        {title}
      </Text>
      <Spacer />
    </HStack>
  )
}

function Title({ item }: { item: Item }) {
  return (
    <Text font={isSmall ? 13 : 14} foregroundStyle={item.done ? "tertiaryLabel" : "label"} lineLimit={1}>
      {item.title}
    </Text>
  )
}

function Row({ item, isLate }: { item: Item; isLate: boolean }) {
  const beside = hasHeadings ? (isLate ? item.when : item.time) : item.when
  return (
    <HStack spacing={8} frame={{ height: ROW }}>
      <Button buttonStyle="plain" intent={TickIntent({ id: item.id, done: !item.done })}>
        <Image
          systemName={item.done ? "checkmark.circle.fill" : "circle"}
          font={16}
          foregroundStyle={item.color ? (item.color as any) : "secondaryLabel"}
        />
      </Button>
      {isSmall ? (
        // iOS gives a small widget one place to go, wherever it is pressed.
        <Title item={item} />
      ) : (
        <Link url={server() + "/?task=" + item.id} buttonStyle="plain">
          <Title item={item} />
        </Link>
      )}
      <Spacer minLength={0} />
      {beside && !isSmall ? (
        <Text font={11} foregroundStyle={isLate ? "systemOrange" : "secondaryLabel"} lineLimit={1}>
          {beside}
        </Text>
      ) : null}
    </HStack>
  )
}

function Home({ answer, since }: { answer: Answer; since?: string }) {
  const shown = lines(answer)
  return (
    <VStack
      alignment="leading"
      spacing={0}
      padding={EDGE}
      frame={{ maxWidth: "infinity", maxHeight: "infinity", alignment: "topLeading" }}
      widgetBackground={{ light: "white", dark: "#1C1C1E" }}
      widgetURL={server() ?? undefined}
    >
      <HStack spacing={6} frame={{ height: HEADER, alignment: "topLeading" }}>
        <Text font={15} fontWeight="bold" foregroundStyle={answer.list === "today" ? "systemOrange" : "systemBlue"}>
          {answer.title}
        </Text>
        <Spacer />
        <Text font={13} foregroundStyle="secondaryLabel" lineLimit={1}>
          {since ? "as of " + since : String(answer.count)}
        </Text>
      </HStack>
      {shown.length ? (
        shown.map((line) =>
          "item" in line ? (
            <Row key={line.item.id} item={line.item} isLate={line.isLate} />
          ) : (
            <Heading key={line.heading} title={line.heading} isLate={line.isLate} />
          ),
        )
      ) : (
        <Text font={13} foregroundStyle="secondaryLabel">
          {answer.list === "today" ? "Nothing left today" : "Nothing in the next 7 days"}
        </Text>
      )}
      <Spacer minLength={0} />
    </VStack>
  )
}

function summary(answer: Answer): string {
  const open = answer.count === 1 ? "1 task" : answer.count + " tasks"
  return answer.late ? open + " · " + answer.late + " late" : open
}

function Lock({ answer }: { answer: Answer }) {
  if (Widget.family === "accessoryInline") {
    return <Text>{answer.next ? answer.count + " · " + answer.next.title : "Nothing left"}</Text>
  }
  if (Widget.family === "accessoryCircular") {
    return (
      <ZStack widgetURL={server() ?? undefined}>
        <AccessoryWidgetBackground />
        <VStack spacing={-2}>
          <Text font={24} fontWeight="semibold">{String(answer.count)}</Text>
          <Text font={9} fontWeight="medium">{answer.list === "today" ? "today" : "7 days"}</Text>
        </VStack>
      </ZStack>
    )
  }
  return (
    <VStack
      alignment="leading"
      spacing={1}
      frame={{ maxWidth: "infinity", maxHeight: "infinity", alignment: "leading" }}
      widgetURL={server() ?? undefined}
    >
      <Text font={12} fontWeight="semibold" lineLimit={1}>{answer.title + " · " + summary(answer)}</Text>
      <Text font={15} fontWeight="medium" lineLimit={1}>{answer.next ? answer.next.title : "Nothing left"}</Text>
      {answer.next?.when ? <Text font={12} foregroundStyle="secondaryLabel" lineLimit={1}>{answer.next.when}</Text> : null}
    </VStack>
  )
}

function Problem({ loaded }: { loaded: Loaded }) {
  const text = loaded.problem === "notConnected" ? "Open Cadence in Scripting to connect it" : "Cadence did not answer"
  return (
    <VStack padding={isAccessory ? 0 : EDGE} widgetBackground={{ light: "white", dark: "#1C1C1E" }}>
      <Text font={isAccessory ? 11 : 13} foregroundStyle="secondaryLabel">{text}</Text>
    </VStack>
  )
}

async function main() {
  const loaded = await load(chosenList())
  const view = !loaded.answer ? (
    <Problem loaded={loaded} />
  ) : isAccessory ? (
    <Lock answer={loaded.answer} />
  ) : (
    <Home answer={loaded.answer} since={loaded.since} />
  )
  // iOS decides when; this is only how soon it would be worth it.
  Widget.present(view, { policy: "after", date: new Date(Date.now() + 15 * 60 * 1000) })
}

main()
