// What the widget asks of a Cadence server, and what it remembers between times.
//
// The key opens two lists and the ticks beside them, and nothing else. It is
// kept in the keychain, where only this script can read it.

export type Item = { id: string; title: string; time?: string; when?: string; color?: string; done: boolean }
export type Day = { title: string; isLate: boolean; items: Item[] }
export type Answer = {
  list: string
  title: string
  count: number
  late: number
  days: Day[]
  next?: { title: string; when?: string }
}
export type ListName = "today" | "upcoming"
export type Loaded = {
  answer?: Answer
  /// When it is from, if the server could not be asked just now.
  since?: string
  problem?: "notConnected" | "noAnswer"
}

const SERVER = "server"
const KEY = "key"

export function server(): string | null {
  return Keychain.get(KEY) ? Keychain.get(SERVER) : null
}

export function forget(): void {
  Keychain.remove(KEY)
  Keychain.remove(SERVER)
  Storage.remove("today")
  Storage.remove("upcoming")
}

/// Only a whole address over HTTPS, and nothing after the name.
export function tidy(address: string): string | null {
  const found = /^https:\/\/([a-z0-9.-]+(?::\d+)?)\/?$/i.exec(address.trim())
  return found ? "https://" + found[1].toLowerCase() : null
}

/// Trades the code the page handed over for a key. Says what went wrong, or
/// nothing.
export async function connect(address: string, code: string): Promise<string | null> {
  try {
    const response = await fetch(address + "/api/widget/key", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ code }),
      timeout: 15,
    })
    const reply = await response.json()
    if (!response.ok || !reply.key) return reply.error ?? "Cadence said no."
    forget()
    if (!Keychain.set(SERVER, address) || !Keychain.set(KEY, reply.key)) return "The key could not be kept."
    return null
  } catch (_) {
    return "Cadence did not answer."
  }
}

function ask(path: string, body?: object): Promise<Response> {
  return fetch(Keychain.get(SERVER) + path, {
    method: body ? "POST" : "GET",
    headers: {
      Authorization: "Bearer " + Keychain.get(KEY),
      ...(body ? { "Content-Type": "application/json" } : {}),
    },
    ...(body ? { body: JSON.stringify(body) } : {}),
    timeout: 12,
  })
}

/// The list as it is now, or as it was when the server last answered.
export async function load(list: ListName): Promise<Loaded> {
  if (!server()) return { problem: "notConnected" }
  try {
    const response = await ask("/api/widget?list=" + list)
    if (response.status === 401) return { problem: "notConnected" }
    if (response.ok) {
      const answer = (await response.json()) as Answer
      Storage.set(list, { answer, at: Date.now() })
      return { answer }
    }
  } catch (_) {
    // No network, or no server: the last answer is better than none.
  }
  const kept = Storage.get<{ answer: Answer; at: number }>(list)
  if (!kept) return { problem: "noAnswer" }
  const at = new Date(kept.at)
  const isToday = at.toDateString() === new Date().toDateString()
  return {
    answer: kept.answer,
    since: isToday ? at.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }) : at.toLocaleDateString(),
  }
}

/// Whether it worked. Drawn again either way, so the widget shows what is so.
export async function setDone(id: string, done: boolean): Promise<boolean> {
  try {
    return (await ask("/api/widget/done", { id, done })).ok
  } catch (_) {
    return false
  }
}
