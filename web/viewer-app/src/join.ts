// The viewer site's join page (/join/, M46): a live session's invite. It opens the session
// in OpenNexus (`opennexus://join#…` until universal links can, D366), says where to get
// the app, and draws the session's last shared view, read-only, decrypted here with the
// invite's key. The fragment stays in the page: only the read capability goes to the
// session's server, as the request's credential, so the server can tell readers from
// strangers without seeing the map.
//
// The view follows the session (OPN-62): whoever edits shares a new one within a few
// seconds, and the page asks again every few seconds while it's showing, with the last
// view's tag, so an unchanged view costs the server a 304 and the page nothing.

import { BundleError, parseBundle, type Bundle } from "../../viewer-core/src/bundle";
import { mount, type ViewerHandle } from "../../viewer-core/src/viewer";
import { appLink, parseInvite, viewURL, type Invite } from "./invite";
import { importKey, openBundle, SealedError } from "./sealed";

export const DOWNLOAD = "https://github.com/jvaudio/opennexus/releases";

/** What the view's request found. */
export type ViewState = "none" | "refused" | "unreachable";

declare global {
  interface Window {
    /** The view's bundle JSON text once drawn (the join tests compare it with the host's). */
    OpenNexusJoin?: { text: string };
  }
}

/** How often the page asks for a newer view while it's showing. */
export const POLL_MS = 3000;
/** The longest it waits between asks after the server couldn't be reached. */
export const POLL_MAX_MS = 60_000;

/** A view and its tag (the server's ETag; null from a server that doesn't send one). */
export interface Fetched {
  bytes: Uint8Array;
  tag: string | null;
}

/**
 * The session's sealed view, "unchanged" when it still has `tag`, or why there isn't one
 * to show.
 */
export async function pollView(i: Invite, tag: string | null = null): Promise<Fetched | "unchanged" | ViewState> {
  const headers: Record<string, string> = { Authorization: `Bearer ${i.read}` };
  if (tag !== null) headers["If-None-Match"] = tag;
  let r: Response;
  try {
    r = await fetch(viewURL(i), { credentials: "omit", cache: "no-store", referrerPolicy: "no-referrer", headers });
  } catch {
    return "unreachable";
  }
  if (r.status === 304) return "unchanged";
  // 404: no view shared yet, or the session has ended (the server deletes everything).
  if (r.status === 404) return "none";
  if (r.status === 401 || r.status === 403) return "refused";
  if (!r.ok) return "unreachable";
  return { bytes: new Uint8Array(await r.arrayBuffer()), tag: r.headers.get("ETag") };
}

/** The session's sealed view, or why there isn't one to show. */
export async function fetchView(i: Invite): Promise<Uint8Array | ViewState> {
  const r = await pollView(i);
  return typeof r === "string" ? (r === "unchanged" ? "unreachable" : r) : r.bytes;
}

/** Waits `ms`, and while the page is hidden, until it shows again (nothing is asked meanwhile). */
function pause(ms: number): Promise<void> {
  return new Promise((done) => {
    setTimeout(() => {
      if (document.visibilityState !== "hidden") {
        done();
        return;
      }
      const shown = (): void => {
        if (document.visibilityState === "hidden") return;
        document.removeEventListener("visibilitychange", shown);
        done();
      };
      document.addEventListener("visibilitychange", shown);
    }, ms);
  });
}

function equalBytes(a: Uint8Array, b: Uint8Array): boolean {
  return a.length === b.length && a.every((x, k) => x === b[k]);
}

function el<K extends keyof HTMLElementTagNameMap>(tag: K, text?: string, cls?: string): HTMLElementTagNameMap[K] {
  const e = document.createElement(tag);
  if (text !== undefined) e.textContent = text;
  if (cls !== undefined) e.className = cls;
  return e;
}

function link(text: string, href: string, cls?: string): HTMLAnchorElement {
  const a = el("a", text, cls);
  a.href = href;
  return a;
}

const notes: Record<ViewState | "damaged" | "newer", string> = {
  none: "The host hasn’t shared a view yet, or the session has ended.",
  refused: "This invite isn’t valid for the session any more. Ask whoever sent it for a new one.",
  unreachable: "Couldn’t reach the session’s server to show its view.",
  damaged: "The session’s view is damaged, so it can’t be shown here.",
  newer: "The session’s view needs a newer viewer than this site has.",
};

/** The invite: open it in the app, get the app, and (when there is one) the view below. */
function bar(i: Invite, fragment: string): HTMLElement {
  // A named region, not a banner: the viewer below brings its own header.
  const header = el("section", undefined, "join-bar");
  header.setAttribute("aria-label", "Invite");
  const text = el("div", undefined, "join-text");
  text.append(
    el("h1", "You’re invited to a live session"),
    el(
      "p",
      i.write === undefined
        ? "Watch it in OpenNexus as it changes. This invite is view only."
        : "Open it in OpenNexus to edit together, live.",
    ),
  );
  const actions = el("div", undefined, "join-actions");
  actions.append(link("Open in OpenNexus", appLink(fragment), "join-open"), link("Get OpenNexus for Mac", DOWNLOAD));
  header.append(text, actions);
  return header;
}

function invalid(): void {
  const main = el("main", undefined, "share");
  main.id = "share";
  main.append(
    el("h1", "This invite is damaged"),
    el("p", "Part of it is missing or was changed. Ask whoever sent it for the link again."),
  );
  document.body.replaceChildren(main);
  document.title = "This invite is damaged · OpenNexus";
  document.documentElement.dataset.onxState = "damaged";
}

/** Each start of the page (a new fragment is a new invite): older polls stop. */
let generation = 0;

/** Stops asking for newer views (tests; a new invite does it too). */
export function stopJoin(): void {
  generation += 1;
}

/** Why a view can't be drawn: damaged, or for a newer viewer. */
async function open(bytes: Uint8Array, key: Uint8Array): Promise<{ text: string; bundle: Bundle } | "damaged" | "newer"> {
  let text: string;
  try {
    text = (await openBundle(bytes, await importKey(key))).text;
  } catch (e) {
    return e instanceof SealedError && e.kind === "newer" ? "newer" : "damaged";
  }
  try {
    return { text, bundle: parseBundle(text) };
  } catch (e) {
    return e instanceof BundleError && e.message.includes("version") ? "newer" : "damaged";
  }
}

export async function startJoin(fragment = location.hash): Promise<void> {
  const mine = ++generation;
  const invite = parseInvite(fragment);
  if (invite === null) {
    invalid();
    return;
  }
  const layout = el("div", undefined, "join-layout");
  const header = bar(invite, fragment);
  const main = el("main", undefined, "join-main");
  const status = el("p", "Looking for the session’s view…", "join-note");
  status.setAttribute("role", "status");
  main.append(status);
  layout.append(header, main);
  document.body.replaceChildren(layout);
  document.title = "Live session · OpenNexus";
  document.documentElement.dataset.onxState = "loading";

  let handle: ViewerHandle | undefined;
  let canvas: string | undefined;
  let shown: Uint8Array | undefined;
  let tag: string | null = null;

  /** Draws a view, or redraws it in place keeping the canvas and camera being looked at. */
  const draw = (text: string, bundle: Bundle): void => {
    if (handle === undefined) {
      // The viewer brings its own main landmark: the view replaces the page's.
      const host = el("div");
      host.id = "opennexus-viewer";
      const area = el("div", undefined, "join-main");
      area.append(host);
      main.replaceWith(area);
      header.querySelector(".join-text")?.append(
        el("p", "Below is the session’s last shared view, read-only. It follows the session within a few seconds."),
      );
      handle = mount(host, bundle, { onSelect: (c) => (canvas = c) });
    } else {
      const host = handle.element.parentElement ?? document.getElementById("opennexus-viewer");
      const view = handle.view();
      // Before mounting: the new viewer shows its first canvas and reports it as selected.
      const was = canvas;
      handle.destroy();
      if (host === null) return;
      handle = mount(host, bundle, { onSelect: (c) => (canvas = c) });
      const at = was === undefined ? -1 : bundle.canvases.findIndex((c) => c.id === was);
      if (at > 0) handle.show(at);
      if (at >= 0) handle.setView(view);
    }
    if (bundle.title !== "") document.title = `${bundle.title} · Live session · OpenNexus`;
    window.OpenNexusJoin = { text };
    document.documentElement.dataset.onxState = "ready";
  };

  let wait = POLL_MS;
  /** 404s in a row since a view was shown (one may be a server restarting). */
  let gone = 0;
  /** One ask; false when there's no point asking again. */
  const step = async (): Promise<boolean> => {
    const r = await pollView(invite, tag);
    if (mine !== generation) return false;
    wait = r === "unreachable" ? Math.min(wait * 2, POLL_MAX_MS) : POLL_MS;
    gone = r === "none" ? gone + 1 : 0;
    if (r === "unchanged") return true;
    if (typeof r === "string") {
      // Before a view is shown, say why there isn't one; once one is, it stays. A view that
      // has gone (404 twice in a row) means the session ended: the page says so and stops.
      if (handle === undefined) {
        status.textContent = notes[r];
        document.documentElement.dataset.onxState = r;
      } else if (r === "none" && gone >= 2) {
        const ended = el("p", "The session has ended. This was its last view.", "join-ended");
        ended.setAttribute("role", "status");
        header.querySelector(".join-text")?.append(ended);
        document.documentElement.dataset.onxState = "ended";
        return false;
      }
      return r !== "refused";
    }
    tag = r.tag;
    if (shown !== undefined && equalBytes(shown, r.bytes)) return true;
    const opened = await open(r.bytes, invite.key);
    if (mine !== generation) return false;
    if (typeof opened === "string") {
      if (handle !== undefined) return true;
      status.textContent = notes[opened];
      document.documentElement.dataset.onxState = opened;
      return false;
    }
    shown = r.bytes;
    draw(opened.text, opened.bundle);
    return true;
  };
  if (!(await step())) return;
  void (async () => {
    while (mine === generation) {
      await pause(wait);
      if (mine !== generation || !(await step())) return;
    }
  })();
}
