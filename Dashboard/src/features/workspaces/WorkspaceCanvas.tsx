import { createCoreSocket, type CoreSocket } from "../../shared/api/coreSocket";
import { CanvasMaterials } from "./CanvasMaterials";
import { CanvasImage, CanvasImagePanel } from "./CanvasImagePanel";
import { cardType, linkData, pastedCard, readImage, type CardType } from "./brainstorm";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  Background,
  BackgroundVariant,
  Controls,
  Handle,
  MiniMap,
  NodeResizer,
  Position,
  ReactFlow,
  type Connection,
  type Edge,
  type Node,
  type NodeChange,
  type ReactFlowInstance,
  type NodeProps,
  type OnSelectionChangeParams
} from "@xyflow/react";
import "@xyflow/react/dist/style.css";
import type { CoreApi } from "../../shared/api/coreApi";
import { buildWebSocketURL } from "../../shared/api/httpClient";
import {
  applyOperations,
  makeElement,
  type WorkspaceConnection,
  type WorkspaceDocument,
  type WorkspaceElement,
  type WorkspaceElementKind,
  type WorkspaceOperation,
  type WorkspaceRecord,
  type WorkspaceTemplate,
  type WorkspaceTransaction
} from "./types";

type CanvasNode = Node<{
  element: WorkspaceElement;
  onPatch: (element: WorkspaceElement) => void;
  widgetHtml?: string;
}, "workspace">;

function textValue(element: WorkspaceElement) {
  return String(element.data.text ?? element.data.title ?? "");
}

function elementIcon(kind: WorkspaceElementKind) {
  switch (kind) {
  case "sticky": return "sticky_note_2";
  case "text": return "text_fields";
  case "shape": return "shapes";
  case "table": return "table";
  case "frame": return "crop_free";
  case "image": return "image";
  case "widget": return "widgets";
  }
}

function isEditableTarget(target: EventTarget | null) {
  if (!(target instanceof HTMLElement)) return false;
  return Boolean(target.closest("input, textarea, select, [contenteditable='true'], iframe"));
}

const workspaceTools: ReadonlyArray<readonly [CardType, string, string]> = [
  ["text", "text_fields", "Text"], ["document", "description", "Document"],
  ["table", "table", "Table"], ["image", "image", "Image"]
];

function sandboxedWidgetDocument(html: string) {
  const policy = "default-src 'none'; img-src data: blob:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; font-src data:";
  return `<!doctype html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="${policy}"><style>html,body{margin:0;width:100%;height:100%;overflow:auto}</style></head><body>${html}</body></html>`;
}

function WorkspaceNode({ data, selected }: NodeProps<CanvasNode>) {
  const { element, onPatch, widgetHtml } = data;
  const [editingTarget, setEditingTarget] = useState<string | null>(null);
  const type = cardType(element);
  const color = element.style.background
    ? String(element.style.background)
    : element.kind === "sticky" ? "#ffd970" : undefined;
  let foreground: string | undefined;
  if (color && /^#[0-9a-f]{6}$/i.test(color)) {
    const [r, g, b] = [1, 3, 5].map(offset => parseInt(color.slice(offset, offset + 2), 16) / 255)
      .map(value => value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4);
    foreground = r * 0.2126 + g * 0.7152 + b * 0.0722 > 0.179 ? "#171717" : "#ffffff";
  }
  const rows = Array.isArray(element.data.rows) ? element.data.rows as unknown[][] : [];
  const columns = Array.isArray(element.data.columns) ? element.data.columns as unknown[] : [];

  return (
    <div
      className={`workspace-node workspace-node-${type === "text" || type === "document" ? "text-card" : element.kind} canvas-card canvas-kind-${type} ${selected ? "is-selected" : ""}`}
      style={{ background: color, color: foreground, transform: `rotate(${element.rotation || 0}deg)` }}
    >
      <NodeResizer
        minWidth={120}
        minHeight={72}
        isVisible={selected}
        onResizeEnd={(_, params) => onPatch({
          ...element,
          bounds: { x: params.x, y: params.y, width: params.width, height: params.height }
        })}
      />
      <header className="canvas-card-title">{String(element.data.title || type)}
        {type === "document" && linkData(String(element.data.url || "")) && <a className="nodrag" href={String(element.data.url)} target="_blank" rel="noreferrer">Open link</a>}
      </header>
      <div className="canvas-card-body">
      {element.kind !== "frame" && <Handle className="workspace-node-handle" type="target" position={Position.Left} />}
      {element.kind === "table" ? (
        <div className="workspace-table">
          <div className="workspace-table-row is-header">
            {columns.map((column, index) => <input className="nodrag" aria-label={"Column " + (index + 1) + " title"} key={index + ":" + String(column)} defaultValue={String(column)}
              onBlur={event => {
                if (event.target.value === column) return;
                const next = [...columns]; next[index] = event.target.value;
                onPatch({ ...element, data: { ...element.data, columns: next } });
              }} />)}
          </div>
          {rows.map((row, rowIndex) => (
            <div className="workspace-table-row" key={rowIndex}>
              {columns.map((_, columnIndex) => {
                const cellKey = `cell-${rowIndex}-${columnIndex}`;
                const cellValue = String(row[columnIndex] ?? "");
                return editingTarget === cellKey ? (
                  <input
                    className="nodrag nowheel"
                    key={columnIndex}
                    autoFocus
                    defaultValue={cellValue}
                    aria-label={`Row ${rowIndex + 1}, column ${columnIndex + 1}`}

                    onKeyDown={(event) => {
                      if (event.key === "Escape") {
                        event.preventDefault();
                        event.currentTarget.blur();
                      }
                    }}
                    onBlur={(event) => {
                      setEditingTarget(null);
                      if (event.target.value === cellValue) return;
                      const nextRows = rows.map((item) => [...item]);
                      nextRows[rowIndex][columnIndex] = event.target.value;
                      onPatch({ ...element, data: { ...element.data, rows: nextRows } });
                    }}
                  />
                ) : (
                  <span
                    className="workspace-table-cell-preview"
                    key={columnIndex}
                    role="textbox"
                    tabIndex={0}
                    title="Double-click to edit"
                    aria-label={`Row ${rowIndex + 1}, column ${columnIndex + 1}. Double-click or press Enter to edit.`}
                    aria-readonly="true"
                    onDoubleClick={(event) => {
                      event.stopPropagation();
                      setEditingTarget(cellKey);
                    }}
                    onKeyDown={(event) => {
                      if (event.key === "Enter") {
                        event.preventDefault();
                        setEditingTarget(cellKey);
                      }
                    }}
                  >
                    {cellValue}
                  </span>
                );
              })}
            </div>
          ))}
          <div className="canvas-table-actions nodrag">
            <button onClick={() => onPatch({ ...element, data: { ...element.data, rows: [...rows, columns.map(() => "")] } })}>+ Row</button>
            <button onClick={() => onPatch({ ...element, data: { ...element.data, columns: [...columns, "Column " + (columns.length + 1)], rows: rows.map(row => [...row, ""]) } })}>+ Column</button>
          </div>
        </div>
      ) : element.kind === "image" ? (
        <CanvasImage card={element} />
      ) : element.kind === "widget" && widgetHtml ? (
        <iframe
          className="workspace-widget-frame nodrag"
          title={textValue(element) || element.id}
          sandbox="allow-scripts"
          srcDoc={sandboxedWidgetDocument(widgetHtml)}
        />
      ) : element.kind === "widget" ? (
        <div className="workspace-widget-placeholder">
          <span className="material-symbols-rounded">widgets</span>
          <strong>{textValue(element) || "HTML widget"}</strong>
          <small>Sandboxed artifact</small>
        </div>
      ) : editingTarget === "text" ? (
        <textarea
          className="workspace-node-text nodrag nowheel"
          autoFocus
          defaultValue={textValue(element)}
          aria-label={`${type} content`}
          onBlur={event => {
            setEditingTarget(null);
            if (event.target.value !== textValue(element)) onPatch({ ...element, data: { ...element.data, text: event.target.value } });
          }}
          onKeyDown={(event) => {
            if (event.key === "Escape") {
              event.preventDefault();
              event.currentTarget.blur();
            }
          }}
        />
      ) : (
        <div
          className="workspace-node-text workspace-node-text-preview"
          role="textbox"
          tabIndex={0}
          title="Double-click to edit"
          aria-label={`${type} content. Double-click or press Enter to edit.`}
          aria-readonly="true"
          onDoubleClick={(event) => {
            event.stopPropagation();
            setEditingTarget("text");
          }}
          onKeyDown={(event) => {
            if (event.key === "Enter") {
              event.preventDefault();
              setEditingTarget("text");
            }
          }}
        >
          {textValue(element)}
        </div>
      )}
      {element.kind !== "frame" && <Handle className="workspace-node-handle" type="source" position={Position.Right} />}
      </div>
    </div>
  );
}

const workspaceNodeTypes = { workspace: WorkspaceNode };

function hasSameSelection(current: string[], next: string[]) {
  return current.length === next.length && current.every((id) => next.includes(id));
}

interface WorkspaceCanvasProps {
  coreApi: CoreApi;
  workspace: WorkspaceRecord;
  templates: WorkspaceTemplate[];
  onBack: () => void;
  showsBackButton?: boolean;
  isActive?: boolean;
}

export function WorkspaceCanvas({ coreApi, workspace, templates, onBack, showsBackButton = true, isActive = true }: WorkspaceCanvasProps) {
  const [document, setDocument] = useState<WorkspaceDocument | null>(null);
  const [history, setHistory] = useState<WorkspaceTransaction[]>([]);
  const [selectedIds, setSelectedIds] = useState<string[]>([]);
  const [moving, setMoving] = useState<Record<string, { x: number; y: number }>>({});
  const [importOpen, setImportOpen] = useState(false);
  const [imageBusy, setImageBusy] = useState(false);
  const [presence, setPresence] = useState<Record<string, string>>({});
  const [connectionState, setConnectionState] = useState<"connecting" | "live" | "offline">("connecting");
  const [activeInspector, setActiveInspector] = useState<"templates" | "layers">("layers");
  const [inspectorOpen, setInspectorOpen] = useState(true);
  const [agents, setAgents] = useState<Record<string, unknown>[]>([]);
  const [agentId, setAgentId] = useState("");
  const [agentPrompt, setAgentPrompt] = useState("");
  const [agentStatus, setAgentStatus] = useState("Ready");
  const [agentBusy, setAgentBusy] = useState(false);
  const [showAgentPicker, setShowAgentPicker] = useState(false);
  const [widgetHtml, setWidgetHtml] = useState<Record<string, string>>({});
  const flow = useRef<ReactFlowInstance | null>(null);
  const surface = useRef<HTMLElement | null>(null);
  const socketRef = useRef<CoreSocket | null>(null);
  const documentRef = useRef<WorkspaceDocument | null>(null);
  const pendingRef = useRef<Record<string, unknown>[]>([]);
  const reconnectRef = useRef<number | null>(null);
  const agentPickerRef = useRef<HTMLDivElement | null>(null);
  const agentPromptRef = useRef<HTMLTextAreaElement | null>(null);

  const replaceDocument = useCallback((next: WorkspaceDocument) => {
    documentRef.current = next;
    setDocument(next);
  }, []);

  const loadDocument = useCallback(async () => {
    const response = await coreApi.fetchWorkspaceDocument(workspace.id);
    const next = response?.document as WorkspaceDocument | undefined;
    if (next) {
      replaceDocument(next);
      setHistory(Array.isArray(response?.transactions) ? response.transactions as unknown as WorkspaceTransaction[] : []);
    }
  }, [coreApi, replaceDocument, workspace.id]);

  useEffect(() => {
    void loadDocument();
    coreApi.fetchAgents({ includeSystem: false }).then((items) => {
      const next = Array.isArray(items) ? items : [];
      setAgents(next);
      setAgentId(String(next[0]?.id || ""));
    });
  }, [coreApi, loadDocument]);

  useEffect(() => {
    if (!showAgentPicker) return;
    const dismissPicker = (event: PointerEvent) => {
      if (!agentPickerRef.current?.contains(event.target as globalThis.Node)) {
        setShowAgentPicker(false);
      }
    };
    window.addEventListener("pointerdown", dismissPicker);
    return () => window.removeEventListener("pointerdown", dismissPicker);
  }, [showAgentPicker]);

  useEffect(() => {
    const textarea = agentPromptRef.current;
    if (!textarea) return;
    textarea.style.height = "0px";
    textarea.style.height = `${Math.min(112, Math.max(34, textarea.scrollHeight))}px`;
  }, [agentPrompt]);

  useEffect(() => {
    const artifactIds = (document?.elements || [])
      .filter((element) => element.kind === "widget")
      .map((element) => String(element.data.artifactId || ""))
      .filter((id) => id && widgetHtml[id] === undefined);
    for (const artifactId of [...new Set(artifactIds)]) {
      coreApi.fetchWidgetArtifact(artifactId).then((artifact) => {
        setWidgetHtml((items) => ({
          ...items,
          [artifactId]: String(artifact?.html || "")
        }));
      });
    }
  }, [coreApi, document?.elements, widgetHtml]);

  useEffect(() => {
    let closed = false;
    let retry = 0;
    const connect = async () => {
      setConnectionState("connecting");
      const ticketResponse = await coreApi.createWorkspaceRealtimeTicket(workspace.id);
      const ticket = String(ticketResponse?.ticket || "");
      if (!ticket || closed) {
        setConnectionState("offline");
        return;
      }
      const revision = documentRef.current?.revision ?? 0;
      const socket = createCoreSocket(buildWebSocketURL(
        `/v1/workspaces/${encodeURIComponent(workspace.id)}/ws?ticket=${encodeURIComponent(ticket)}&revision=${revision}`
      ));
      socketRef.current = socket;
      socket.onopen = () => {
        retry = 0;
        setConnectionState("live");
        for (const message of pendingRef.current) socket.send(JSON.stringify(message));
        pendingRef.current = [];
      };
      socket.onmessage = (event) => {
        const message = JSON.parse(String(event.data)) as Record<string, unknown>;
        if (message.kind === "ready" && message.document) {
          replaceDocument(message.document as WorkspaceDocument);
        } else if (message.kind === "transaction_committed" && message.transaction) {
          const transaction = message.transaction as unknown as WorkspaceTransaction;
          const current = documentRef.current;
          if (current) replaceDocument(applyOperations(current, transaction.operations, transaction.revision));
          setHistory((items) => [transaction, ...items.filter((item) => item.id !== transaction.id)]);
        } else if (message.kind === "transaction_rejected") {
          setAgentStatus("A canvas edit conflicted and was reloaded.");
          void loadDocument();
        } else if (message.kind === "presence" && message.presence) {
          const item = message.presence as { actor?: { id?: string; displayName?: string }; status?: string };
          const id = String(item.actor?.id || "");
          if (id) setPresence((items) => ({ ...items, [id]: String(item.actor?.displayName || id) }));
        } else if (message.kind === "agent_status") {
          setAgentStatus(String(message.message || "Agent is editing"));
        }
      };
      socket.onclose = () => {
        if (closed) return;
        setConnectionState("offline");
        retry += 1;
        reconnectRef.current = window.setTimeout(connect, Math.min(8000, 700 * 2 ** retry));
      };
      socket.onerror = () => socket.close();
    };
    void connect();
    return () => {
      closed = true;
      if (reconnectRef.current) window.clearTimeout(reconnectRef.current);
      socketRef.current?.close();
    };
  }, [coreApi, loadDocument, replaceDocument, workspace.id]);

  const commit = useCallback(async (operations: WorkspaceOperation[], summary: string) => {
    const current = documentRef.current;
    if (!current || operations.length === 0) return;
    const expectedElementRevisions: Record<string, number> = {};
    for (const operation of operations) {
      const element = operation.element;
      const existing = element ? current.elements.find((item) => item.id === element.id) : undefined;
      if (existing && operation.kind !== "element.create") expectedElementRevisions[existing.id] = existing.revision;
      if (operation.targetId) {
        const target = current.elements.find((item) => item.id === operation.targetId);
        if (target) expectedElementRevisions[target.id] = target.revision;
      }
    }
    const request = {
      id: `tx-${crypto.randomUUID()}`,
      baseRevision: current.revision,
      expectedElementRevisions,
      operations,
      summary
    };
    replaceDocument(applyOperations(current, operations));
    const message = { kind: "transaction", transactionRequest: request };
    if (socketRef.current?.readyState === WebSocket.OPEN) {
      socketRef.current.send(JSON.stringify(message));
    } else {
      pendingRef.current.push(message);
      const committed = await coreApi.applyWorkspaceTransaction(workspace.id, request);
      if (committed) {
        const transaction = committed as unknown as WorkspaceTransaction;
        const latest = documentRef.current;
        if (latest) replaceDocument(applyOperations(latest, transaction.operations, transaction.revision));
        setHistory((items) => [transaction, ...items]);
      } else {
        await loadDocument();
      }
    }
  }, [coreApi, loadDocument, replaceDocument, workspace.id]);

  const patchElement = useCallback((element: WorkspaceElement) => {
    void commit([{ kind: "element.update", element }], `Updated ${element.kind}`);
  }, [commit]);

  const nodes = useMemo<CanvasNode[]>(() => (document?.elements || []).map((element) => ({
    id: element.id,
    type: "workspace",
    width: element.bounds.width,
    height: element.bounds.height,
    position: moving[element.id] || { x: element.bounds.x, y: element.bounds.y },
    style: { width: element.bounds.width, height: element.bounds.height, zIndex: element.zIndex },
    parentId: element.parentId || undefined,
    extent: element.parentId ? "parent" : undefined,
    data: {
      element,
      onPatch: patchElement,
      widgetHtml: element.kind === "widget"
        ? widgetHtml[String(element.data.artifactId || "")]
        : undefined
    },
    selected: selectedIds.includes(element.id)
  })), [document?.elements, moving, patchElement, selectedIds, widgetHtml]);

  // React Flow only reports changes for controlled nodes. Keep temporary drag
  // coordinates local and persist the final bounds through the normal transaction.
  const onNodesChange = useCallback((changes: NodeChange<CanvasNode>[]) => {
    if (changes.some(change => change.type === "select")) {
      setSelectedIds(previous => {
        const selected = new Set(previous);
        for (const change of changes) {
          if (change.type !== "select") continue;
          if (change.selected) selected.add(change.id);
          else selected.delete(change.id);
        }
        return [...selected];
      });
    }
    if (changes.some(change => change.type === "position")) {
      setMoving(previous => {
        const next = { ...previous };
        for (const change of changes) {
          if (change.type !== "position") continue;
          if (change.dragging && change.position) next[change.id] = change.position;
          else delete next[change.id];
        }
        return next;
      });
    }
  }, []);

  const edges = useMemo<Edge[]>(() => (document?.connections || []).map((connection) => ({
    id: connection.id,
    source: connection.sourceElementId,
    target: connection.targetElementId,
    label: connection.label || undefined,
    animated: Boolean(connection.style.animated),
    style: { stroke: String(connection.style.stroke || "#7c8cff") }
  })), [document?.connections]);

  const addElement = useCallback((type: CardType, fields: Record<string, unknown> = {}) => {
    const current = documentRef.current;
    if (!current) return;
    const element = makeElement(type === "document" ? "text" : type, current.elements.length);
    element.data = { ...element.data, ...fields };
    if (type === "document") {
      element.data.cardType = "document";
      element.bounds.width = 340;
      element.bounds.height = 220;
    }
    // Place new material beside existing cards so their connection points stay accessible.
    const occupied = current.elements.filter(item => item.kind !== "frame");
    element.bounds.x = 120;
    element.bounds.y = 100;
    for (let attempt = 0; attempt < occupied.length * 3 + 1; attempt++) {
      const overlaps = occupied.filter(({ bounds }) =>
        element.bounds.x < bounds.x + bounds.width + 32 && element.bounds.x + element.bounds.width + 32 > bounds.x &&
        element.bounds.y < bounds.y + bounds.height + 32 && element.bounds.y + element.bounds.height + 32 > bounds.y);
      if (!overlaps.length) break;
      element.bounds.x += 400;
      if (element.bounds.x > 920) {
        element.bounds.x = 120;
        element.bounds.y = Math.max(...overlaps.map(item => item.bounds.y + item.bounds.height)) + 32;
      }
    }
    void commit([{ kind: "element.create", element }], "Added " + type);
    setSelectedIds([element.id]);
    const api = flow.current;
    const rect = surface.current?.getBoundingClientRect();
    if (api && rect) {
      const center = { x: element.bounds.x + element.bounds.width / 2, y: element.bounds.y + element.bounds.height / 2 };
      const screen = api.flowToScreenPosition(center);
      if (screen.x < rect.left + 60 || screen.x > rect.right - 60 || screen.y < rect.top + 60 || screen.y > rect.bottom - 80) {
        void api.setCenter(center.x, center.y, { zoom: api.getZoom() });
      }
    }
  }, [commit]);

  useEffect(() => {
    if (!isActive || importOpen) return;
    function paste(event: ClipboardEvent) {
      if (event.defaultPrevented || isEditableTarget(event.target) || !event.clipboardData) return;
      const image = Array.from(event.clipboardData.items).find(item => item.type.startsWith("image/"))?.getAsFile();
      const text = event.clipboardData.getData("text/uri-list") || event.clipboardData.getData("text/plain");
      if (!image && !text) return;
      event.preventDefault();
      if (image) {
        void Promise.resolve().then(() => readImage(image)).then(url => addElement("image", { url, title: image.name }))
          .catch(error => setAgentStatus(String(error.message)));
      } else {
        const card = pastedCard(text);
        addElement(card.type, card.data);
      }
    }
    window.addEventListener("paste", paste);
    return () => window.removeEventListener("paste", paste);
  }, [addElement, isActive, importOpen]);

  const deleteSelection = () => {
    void commit(selectedIds.map((targetId) => ({ kind: "element.delete" as const, targetId })), `Deleted ${selectedIds.length} element(s)`);
    setSelectedIds([]);
  };

  const duplicateSelection = () => {
    const selected = (document?.elements || []).filter((element) => selectedIds.includes(element.id));
    const operations = selected.map((element) => ({
      kind: "element.create" as const,
      element: {
        ...element,
        id: `el-${crypto.randomUUID()}`,
        bounds: { ...element.bounds, x: element.bounds.x + 32, y: element.bounds.y + 32 },
        revision: 0
      }
    }));
    void commit(operations, `Duplicated ${operations.length} element(s)`);
  };

  const groupSelection = () => {
    const groupId = `group-${crypto.randomUUID()}`;
    const operations = (document?.elements || [])
      .filter((element) => selectedIds.includes(element.id))
      .map((element) => ({ kind: "element.update" as const, element: { ...element, groupId } }));
    void commit(operations, `Grouped ${operations.length} element(s)`);
  };

  const ungroupSelection = () => {
    const operations = (document?.elements || [])
      .filter((element) => selectedIds.includes(element.id) && element.groupId)
      .map((element) => ({ kind: "element.update" as const, element: { ...element, groupId: null } }));
    void commit(operations, `Ungrouped ${operations.length} element(s)`);
  };

  const alignSelection = () => {
    const selected = (document?.elements || []).filter((element) => selectedIds.includes(element.id));
    if (selected.length < 2) return;
    const x = Math.min(...selected.map((element) => element.bounds.x));
    void commit(selected.map((element) => ({
      kind: "element.update" as const,
      element: { ...element, bounds: { ...element.bounds, x } }
    })), "Aligned selection");
  };

  const distributeSelection = () => {
    const selected = (document?.elements || [])
      .filter((element) => selectedIds.includes(element.id))
      .sort((a, b) => a.bounds.x - b.bounds.x);
    if (selected.length < 3) return;
    const first = selected[0].bounds.x;
    const last = selected[selected.length - 1].bounds.x;
    const step = (last - first) / (selected.length - 1);
    void commit(selected.map((element, index) => ({
      kind: "element.update" as const,
      element: { ...element, bounds: { ...element.bounds, x: first + step * index } }
    })), "Distributed selection");
  };

  const bringToFront = () => {
    const maxZ = Math.max(0, ...(document?.elements || []).map((element) => element.zIndex));
    const selected = (document?.elements || []).filter((element) => selectedIds.includes(element.id));
    void commit(selected.map((element, index) => ({
      kind: "element.update" as const,
      element: { ...element, zIndex: maxZ + index + 1 }
    })), "Brought selection to front");
  };

  const undoLatest = async () => {
    const transaction = history[0];
    if (!transaction) return;
    await coreApi.undoWorkspaceTransaction(workspace.id, transaction.id);
    await loadDocument();
  };

  const onConnect = (connection: Connection) => {
    if (!connection.source || !connection.target) return;
    const item: WorkspaceConnection = {
      id: `edge-${crypto.randomUUID()}`,
      sourceElementId: connection.source,
      targetElementId: connection.target,
      style: {},
      revision: 0
    };
    void commit([{ kind: "connection.create", connection: item }], "Connected elements");
  };

  const onSelectionChange = useCallback(({ nodes: nextNodes }: OnSelectionChangeParams) => {
    const ids = nextNodes.map((node) => node.id);
    setSelectedIds((current) => hasSameSelection(current, ids) ? current : ids);
    const socket = socketRef.current;
    if (socket?.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify({
        kind: "presence",
        presence: {
          actor: { kind: "user", id: "dashboard", displayName: "You" },
          selectedElementIds: ids,
          status: "active"
        }
      }));
    }
  }, []);

  const sendAgentPrompt = async () => {
    const prompt = agentPrompt.trim();
    if (!agentId || !prompt || agentBusy) return;
    setAgentBusy(true);
    setAgentStatus("Creating workspace session…");
    try {
      const session = await coreApi.createAgentSession(agentId, {
        title: workspace.title,
        workspaceId: workspace.id,
        projectId: workspace.projectId || undefined
      });
      const sessionId = String(session?.id || "");
      if (!sessionId) {
        setAgentStatus("Could not create agent session.");
        return;
      }
      setAgentPrompt("");
      setAgentStatus("Agent is working…");
      const response = await coreApi.postAgentSessionMessage(agentId, sessionId, {
        userId: "dashboard",
        content: prompt,
        attachments: [],
        spawnSubSession: false,
        mode: "auto"
      });
      setAgentStatus(response ? "Agent run completed" : "Agent run failed");
      await loadDocument();
    } catch {
      setAgentStatus("Agent run failed");
    } finally {
      setAgentBusy(false);
    }
  };

  useEffect(() => {
    if (!isActive) return;
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || isEditableTarget(event.target)) return;
      const command = event.metaKey || event.ctrlKey;
      if (command && event.key.toLowerCase() === "z" && !event.shiftKey) {
        event.preventDefault();
        void undoLatest();
      } else if (command && event.key.toLowerCase() === "d" && selectedIds.length) {
        event.preventDefault();
        duplicateSelection();
      } else if ((event.key === "Delete" || event.key === "Backspace") && selectedIds.length) {
        event.preventDefault();
        deleteSelection();
      } else if (event.key === "Escape") {
        if (showAgentPicker) {
          setShowAgentPicker(false);
        } else if (selectedIds.length) {
          setSelectedIds([]);
        } else if (inspectorOpen) {
          setInspectorOpen(false);
        }
      }
    };
    window.addEventListener("keydown", handleKeyDown);
    return () => window.removeEventListener("keydown", handleKeyDown);
  });

  if (!document) {
    return (
      <div className="workspace-loading workspace-loading-editor" role="status">
        <span className="workspace-spinner" aria-hidden="true" />
        <span>Loading Workspace…</span>
      </div>
    );
  }

  const selected = selectedIds.length === 1 ? document.elements.find(item => item.id === selectedIds[0]) : undefined;
  const patchData = (id: string, fields: Record<string, unknown>) => {
    const item = documentRef.current?.elements.find(entry => entry.id === id);
    if (item) patchElement({ ...item, data: { ...item.data, ...fields } });
  };
  const exportCanvas = () => {
    const file = {
      format: "sloppy.canvas",
      version: 1,
      title: workspace.title,
      document
    };
    const url = URL.createObjectURL(new Blob([JSON.stringify(file, null, 2)], { type: "application/json" }));
    const link = window.document.createElement("a");
    const title = workspace.title.replace(/[<>:"/\\|?*]/g, "_").trim().replace(/\.+$/, "") || "Workspace";
    link.href = url;
    link.download = `${title}.canvas`;
    link.click();
    window.setTimeout(() => URL.revokeObjectURL(url), 1000);
  };

  return (
    <section className={`workspace-editor ${inspectorOpen ? "has-inspector" : ""}`} data-testid="workspace-editor">
      <main ref={surface} className="workspace-canvas" aria-label={`${workspace.title} canvas`}>
        <ReactFlow
          onInit={instance => { flow.current = instance; }}
          id={workspace.id}
          nodes={nodes}
          edges={edges}
          nodeTypes={workspaceNodeTypes}
          onNodesChange={onNodesChange}
          onConnect={onConnect}
          onSelectionChange={onSelectionChange}
          onNodeDragStop={(_, node, moved) => {
            const operations: WorkspaceOperation[] = [];
            for (const item of moved.length ? moved : [node]) {
              const element = documentRef.current?.elements.find((entry) => entry.id === item.id);
              if (!element || (element.bounds.x === item.position.x && element.bounds.y === item.position.y)) continue;
              operations.push({ kind: "element.update", element: { ...element, bounds: { ...element.bounds, ...item.position } } });
            }
            if (operations.length > 0) void commit(operations, "Moved selection");
          }}
          fitView
          fitViewOptions={{ maxZoom: 1.25, padding: 0.16 }}
          minZoom={0.08}
          maxZoom={3}
          deleteKeyCode={null}
          multiSelectionKeyCode={["Meta", "Shift"]}
        >
          <Background
            variant={BackgroundVariant.Dots}
            color="color-mix(in srgb, var(--workspace-canvas-dot) 45%, transparent)"
            gap={24}
            size={1}
          />
          <Controls position="bottom-left" showInteractive={false} />
          <MiniMap
            pannable
            zoomable
            ariaLabel="Workspace map"
            bgColor="#0b0b0b"
            maskColor="rgba(5, 5, 5, 0.62)"
            maskStrokeColor="#b0b0b0"
            maskStrokeWidth={1.5}
            nodeBorderRadius={3}
            nodeStrokeWidth={0}
            nodeColor={(node) => (node.data as CanvasNode["data"]).element.kind === "sticky" ? "#d7b75f" : "#a1a1a1"}
            style={{ width: 170, height: 112 }}
          />
        </ReactFlow>
      </main>

      <header className="workspace-editor-topbar">
        {showsBackButton && (
          <>
            <button className="workspace-back-button" type="button" onClick={onBack} aria-label="Back to workspaces">
              <span className="material-symbols-rounded" aria-hidden="true">arrow_back</span>
              <span>Workspaces</span>
            </button>
            <span className="workspace-toolbar-divider" aria-hidden="true" />
          </>
        )}
        <div className="workspace-title-block">
          <strong>{workspace.title}</strong>
          <span>{document.elements.length} elements · Revision {document.revision}</span>
        </div>
        <div className="workspace-presence">
          {Object.entries(presence).slice(0, 4).map(([id, name]) => (
            <span className="workspace-avatar" title={name} key={id}>{name.slice(0, 1).toUpperCase()}</span>
          ))}
          <span className={`workspace-live-state is-${connectionState}`} role="status">
            {connectionState === "live" ? "Live" : connectionState === "connecting" ? "Connecting" : "Offline"}
          </span>
        </div>
        <button className="workspace-button workspace-toolbar-action" type="button" disabled={!history[0]} onClick={() => void undoLatest()} title="Undo (⌘Z)">
          <span className="material-symbols-rounded" aria-hidden="true">undo</span><span>Undo</span>
        </button>
        <button className="workspace-icon-button" type="button" onClick={exportCanvas} aria-label="Export .canvas file" title="Export .canvas file">
          <span className="material-symbols-rounded" aria-hidden="true">download</span>
        </button>
        <button
          className={`workspace-icon-button ${inspectorOpen ? "is-active" : ""}`}
          type="button"
          onClick={() => setInspectorOpen((value) => !value)}
          aria-label={inspectorOpen ? "Hide inspector" : "Show inspector"}
          aria-pressed={inspectorOpen}
          data-testid="workspace-inspector-toggle"
        >
          <span className="material-symbols-rounded" aria-hidden="true">right_panel_open</span>
        </button>
      </header>

      <aside className="workspace-tool-palette" aria-label="Canvas tools" data-testid="workspace-tool-palette">
        {workspaceTools.map(([kind, icon, title]) => (
          <button type="button" key={kind} onClick={() => addElement(kind)} title={title} aria-label={`Add ${title}`} data-testid={`workspace-add-${kind}`}>
            <span className="material-symbols-rounded" aria-hidden="true">{icon}</span>
            <span>{title}</span>
          </button>
        ))}
        <button onClick={() => setImportOpen(value => !value)} aria-label="Import material">
          <span className="material-symbols-rounded">upload_file</span><span>Import</span>
        </button>
      </aside>
      {importOpen && <CanvasMaterials api={coreApi} project={workspace.projectId} close={() => setImportOpen(false)}
        onAdd={material => addElement(material.type, material.data)} />}

      {!importOpen && inspectorOpen && (
        <aside className="workspace-inspector" aria-label="Workspace inspector" data-testid="workspace-inspector">
          <header className="workspace-inspector-header">
            <strong>Inspector</strong>
            <button className="workspace-icon-button" type="button" onClick={() => setInspectorOpen(false)} aria-label="Close inspector">
              <span className="material-symbols-rounded" aria-hidden="true">close</span>
            </button>
          </header>
          <nav className="workspace-inspector-tabs" aria-label="Inspector sections">
            {(["layers", "templates"] as const).map((panel) => (
              <button
                className={activeInspector === panel ? "active" : ""}
                type="button"
                onClick={() => setActiveInspector(panel)}
                aria-pressed={activeInspector === panel}
                key={panel}
              >
                {panel === "layers" ? "Layers" : "Templates"}
              </button>
            ))}
          </nav>
          {activeInspector === "templates" && (
            <div className="workspace-template-list">
              {templates.length ? templates.map((template) => (
                <button type="button" key={template.id} onClick={() => void coreApi.applyWorkspaceTemplate(workspace.id, template.id).then(loadDocument)}>
                  <span className="workspace-inspector-row-icon material-symbols-rounded" aria-hidden="true">space_dashboard</span>
                  <span><strong>{template.title}</strong><small>{template.description || template.category}</small></span>
                </button>
              )) : <p className="workspace-inspector-empty">No templates available.</p>}
            </div>
          )}
          {activeInspector === "layers" && (
            <div className="workspace-layer-list">
              {document.elements.length ? [...document.elements].sort((a, b) => b.zIndex - a.zIndex).map((element) => (
                <button
                  type="button"
                  className={selectedIds.includes(element.id) ? "active" : ""}
                  onClick={() => setSelectedIds([element.id])}
                  key={element.id}
                  data-testid="workspace-layer"
                >
                  <span className="workspace-inspector-row-icon material-symbols-rounded" aria-hidden="true">{elementIcon(element.kind)}</span>
                  <span><strong>{textValue(element) || element.kind}</strong><small>{cardType(element)}</small></span>
                  <span className="workspace-layer-index">{element.zIndex}</span>
                </button>
              )) : <p className="workspace-inspector-empty">Add something to see it here.</p>}
            </div>
          )}
        </aside>
      )}

      {selectedIds.length > 0 && (
        <div className="workspace-selection-bar" role="toolbar" aria-label={`Actions for ${selectedIds.length} selected elements`} data-testid="workspace-selection-bar">
          {selected && <input type="color" aria-label="Card color" defaultValue={String(selected.style.background || "#f4efd6")} key={selected.id}
            onChange={event => patchElement({ ...selected, style: { ...selected.style, background: event.target.value } })} />}
          <span className="workspace-selection-count">{selectedIds.length} selected</span>
          <span className="workspace-toolbar-divider" aria-hidden="true" />
          <button type="button" onClick={duplicateSelection} aria-label="Duplicate selection" title="Duplicate (⌘D)">
            <span className="material-symbols-rounded" aria-hidden="true">content_copy</span>
          </button>
          <button type="button" disabled={selectedIds.length < 2} onClick={groupSelection} aria-label="Group selection" title="Group">
            <span className="material-symbols-rounded" aria-hidden="true">select_all</span>
          </button>
          <button type="button" onClick={ungroupSelection} aria-label="Ungroup selection" title="Ungroup">
            <span className="material-symbols-rounded" aria-hidden="true">deselect</span>
          </button>
          <button type="button" disabled={selectedIds.length < 2} onClick={alignSelection} aria-label="Align selection left" title="Align left">
            <span className="material-symbols-rounded" aria-hidden="true">format_align_left</span>
          </button>
          <button type="button" disabled={selectedIds.length < 3} onClick={distributeSelection} aria-label="Distribute selection" title="Distribute horizontally">
            <span className="material-symbols-rounded" aria-hidden="true">horizontal_distribute</span>
          </button>
          <button type="button" onClick={bringToFront} aria-label="Bring selection to front" title="Bring to front">
            <span className="material-symbols-rounded" aria-hidden="true">flip_to_front</span>
          </button>
          <span className="workspace-toolbar-divider" aria-hidden="true" />
          <button className="is-danger" type="button" onClick={deleteSelection} aria-label="Delete selection" title="Delete">
            <span className="material-symbols-rounded" aria-hidden="true">delete</span>
          </button>
        </div>
      )}

      <div className={`workspace-agent-dock ${agentBusy ? "is-working" : ""}`} data-testid="workspace-agent-composer">
        <div className="workspace-agent-picker actor-team-search" ref={agentPickerRef}>
          <button type="button" onClick={() => setShowAgentPicker((value) => !value)} aria-haspopup="listbox" aria-expanded={showAgentPicker}>
            <span className="workspace-agent-avatar material-symbols-rounded" aria-hidden="true">auto_awesome</span>
            <span>{String(agents.find((agent) => agent.id === agentId)?.name || agentId || "Choose Agent")}</span>
            <span className="material-symbols-rounded" aria-hidden="true">expand_more</span>
          </button>
          {showAgentPicker && (
            <div className="actor-team-search-results" role="listbox" aria-label="Workspace agent">
              {agents.map((agent) => (
                <button type="button" role="option" aria-selected={String(agent.id) === agentId} key={String(agent.id)} onClick={() => { setAgentId(String(agent.id)); setShowAgentPicker(false); }}>
                  {String(agent.name || agent.id)}
                </button>
              ))}
            </div>
          )}
          </div>
        {selected?.kind === "image" ? <CanvasImagePanel key={selected.id} api={coreApi} card={selected}
          sources={document.connections.filter(edge => edge.targetElementId === selected.id)
            .flatMap(edge => document.elements.filter(item => item.id === edge.sourceElementId))}
          agent={agentId} workspace={workspace} patch={patchData} busy={imageBusy} setBusy={setImageBusy} report={setAgentStatus} /> :
        <div className="workspace-agent-input">
          <textarea
            ref={agentPromptRef}
            rows={2}
            value={agentPrompt}
            onChange={(event) => setAgentPrompt(event.target.value)}
            onKeyDown={(event) => {
              if ((event.metaKey || event.ctrlKey) && event.key === "Enter") {
                event.preventDefault();
                void sendAgentPrompt();
              }
            }}
            placeholder="Ask an agent to build on this canvas…"
            aria-label="Message workspace agent"
          />
          <button type="button" disabled={!agentId || !agentPrompt.trim() || agentBusy} onClick={() => void sendAgentPrompt()} aria-label="Send to agent">
            <span className="material-symbols-rounded" aria-hidden="true">arrow_upward</span>
          </button>
        </div>}
        <div className="workspace-agent-meta">
          <span className="workspace-agent-status" role="status" aria-live="polite">
            {agentBusy && <span className="workspace-status-pulse" aria-hidden="true" />}{agentStatus}
          </span>
          <span className="workspace-agent-shortcut">⌘↵</span>
        </div>
      </div>
    </section>
  );
}
