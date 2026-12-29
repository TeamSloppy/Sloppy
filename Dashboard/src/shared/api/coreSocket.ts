import { changeOpenCoreStreams, recordCorePayload } from "./requestPerformance";

type SocketEvent<T> = ((event: T) => void) | null;
export interface CoreSocket {
  readonly readyState: number;
  onopen: SocketEvent<Event>;
  onmessage: SocketEvent<MessageEvent>;
  onerror: SocketEvent<Event>;
  onclose: SocketEvent<CloseEvent>;
  send: (text: string) => void;
  close: () => void;
}

export function createCoreSocket(url: string): CoreSocket {
  const desktop = window.sloppyDesktop;
  if (!desktop || !window.__SLOPPY_CONFIG__?.desktopRelay) {
    const socket = new WebSocket(url);
    if (!desktop) return socket;
    socket.addEventListener("open", () => {
      changeOpenCoreStreams(1);
      socket.addEventListener("close", () => changeOpenCoreStreams(-1), { once: true });
    }, { once: true });
    socket.addEventListener("message", (event) => recordCorePayload("received", event.data));
    const send = socket.send.bind(socket);
    socket.send = (text) => {
      const open = socket.readyState === WebSocket.OPEN;
      send(text);
      if (open) recordCorePayload("sent", text);
    };
    return socket;
  }
  const target = new URL(url);
  if (target.protocol !== "sloppy-desktop:" || target.host !== window.location.host) {
    throw new Error("Unrecognized instance address.");
  }
  const id = crypto.randomUUID().toUpperCase();
  let state: number = WebSocket.CONNECTING;
  let counted = false;
  const socket: CoreSocket = {
    get readyState() { return state; },
    onopen: null, onmessage: null, onerror: null, onclose: null,
    send(text) {
      if (state !== WebSocket.OPEN) throw new DOMException("Stream is closed.", "InvalidStateError");
      pending = pending.then(() => desktop.stream(id, "data", text))
        .then(() => recordCorePayload("sent", text)).catch(fail);
    },
    close() {
      if (state >= WebSocket.CLOSING) return;
      state = WebSocket.CLOSING;
      pending = pending.then(() => desktop.stream(id, "close")).then(() => finish(true)).catch(fail);
    }
  };
  const unlisten = desktop.listen(id, (action, text) => {
    if (action === "close") finish(false);
    else if (state < WebSocket.CLOSING) {
      recordCorePayload("received", text);
      socket.onmessage?.(new MessageEvent("message", { data: text }));
    }
  });
  function finish(clean: boolean) {
    if (state === WebSocket.CLOSED) return;
    state = WebSocket.CLOSED;
    if (counted) changeOpenCoreStreams(-1);
    unlisten();
    socket.onclose?.(new CloseEvent("close", { code: clean ? 1000 : 1006, wasClean: clean }));
  }
  function fail() {
    if (state === WebSocket.CLOSED) return;
    socket.onerror?.(new Event("error"));
    finish(false);
  }
  let pending = desktop.stream(id, "open", target.pathname + target.search).then(() => {
    if (state !== WebSocket.CONNECTING) return;
    state = WebSocket.OPEN;
    counted = true;
    changeOpenCoreStreams(1);
    socket.onopen?.(new Event("open"));
  }).catch(fail);
  return socket;
}
