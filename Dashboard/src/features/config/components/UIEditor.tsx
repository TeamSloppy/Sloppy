import React, { useCallback, useEffect, useState } from "react";
import { loadHoverSoundPreference, persistHoverSoundPreference } from "../../../shared/ui/hoverSound";
import {
  applyDashboardAccent,
  DASHBOARD_ACCENT_STORAGE_KEY,
  DASHBOARD_THEMES,
  type DashboardThemeId,
  loadDashboardTheme,
  persistDashboardTheme,
  resolveDashboardAccent
} from "../../../shared/ui/dashboardTheme";

const PRESET_COLORS = [
  "#ccff00",
  "#00ffff",
  "#ff00ff",
  "#ffcc00",
  "#ff6600",
  "#00ff88",
  "#6366f1",
  "#f43f5e",
  "#3b82f6",
  "#a855f7",
  "#ec4899",
  "#14b8a6",
];

function parseLines(value: string): string[] {
  return value
    .split("\n")
    .map((item) => item.trim())
    .filter(Boolean);
}

function isValidHex(value: string): boolean {
  return /^#([0-9a-fA-F]{3}){1,2}$/.test(value);
}

interface UIEditorProps {
  draftConfig: Record<string, any>;
  mutateDraft: (mutator: (draft: Record<string, any>) => void) => void;
}

export function UIEditor({ draftConfig, mutateDraft }: UIEditorProps) {
  const desktop = Boolean(globalThis.window?.__SLOPPY_CONFIG__?.desktopConnectionManaged);
  const [selectedTheme, setSelectedTheme] = useState<DashboardThemeId>(loadDashboardTheme);
  const [accentColor, setAccentColor] = useState(() => resolveDashboardAccent(loadDashboardTheme()));
  const [hexInput, setHexInput] = useState(() => resolveDashboardAccent(loadDashboardTheme()));
  const [hoverSoundsEnabled, setHoverSoundsEnabled] = useState(loadHoverSoundPreference);
  const dashboardAuthEnabled = Boolean(draftConfig?.ui?.dashboardAuth?.enabled);
  const dashboardAuthToken = String(draftConfig?.ui?.dashboardAuth?.token || "");
  const terminalEnabled = Boolean(draftConfig?.ui?.dashboardTerminal?.enabled);
  const terminalLocalOnly =
    draftConfig?.ui?.dashboardTerminal?.localOnly == null ? true : Boolean(draftConfig?.ui?.dashboardTerminal?.localOnly);
  const preToolsHook = draftConfig?.toolHooks?.preTools || {};
  const preToolsEnabled = Boolean(preToolsHook.enabled);
  const preToolsCommand = String(preToolsHook.command || "");
  const preToolsArguments = Array.isArray(preToolsHook.arguments) ? preToolsHook.arguments.join("\n") : "";
  const preToolsTimeoutMs = Number(preToolsHook.timeoutMs || 2000);
  const preToolsMaxOutputBytes = Number(preToolsHook.maxOutputBytes || 65536);
  const preToolsFailurePolicy = String(preToolsHook.failurePolicy || "block") === "allow" ? "allow" : "block";
  const parsedToolBudgetExhausted = Number(draftConfig?.toolBudgetExhausted ?? 60);
  const toolBudgetExhausted = Number.isFinite(parsedToolBudgetExhausted)
    ? Math.max(0, parsedToolBudgetExhausted)
    : 60;

  const commitColor = useCallback((color: string) => {
    const normalized = color.trim().toLowerCase();
    if (!isValidHex(normalized)) {
      return;
    }
    setAccentColor(normalized);
    setHexInput(normalized);
    try {
      localStorage.setItem(DASHBOARD_ACCENT_STORAGE_KEY, normalized);
    } catch {
      // Keep the color active for the current page session.
    }
    applyDashboardAccent(normalized);
  }, []);

  const handleThemeChange = useCallback((themeId: DashboardThemeId) => {
    setSelectedTheme(themeId);
    persistDashboardTheme(themeId);

    let hasCustomAccent = false;
    try {
      hasCustomAccent = Boolean(localStorage.getItem(DASHBOARD_ACCENT_STORAGE_KEY));
    } catch {
      // Storage is optional; use the selected theme's resolved accent.
    }
    if (!hasCustomAccent) {
      const nextAccent = resolveDashboardAccent(themeId);
      setAccentColor(nextAccent);
      setHexInput(nextAccent);
      applyDashboardAccent(nextAccent);
    }
  }, []);

  const handlePickerChange = useCallback((event: React.ChangeEvent<HTMLInputElement>) => {
    commitColor(event.target.value);
  }, [commitColor]);

  const handleHexChange = useCallback((event: React.ChangeEvent<HTMLInputElement>) => {
    let value = event.target.value;
    if (value && !value.startsWith("#")) {
      value = "#" + value;
    }
    setHexInput(value);
    if (isValidHex(value)) {
      commitColor(value);
    }
  }, [commitColor]);

  const handleHexBlur = useCallback(() => {
    if (!isValidHex(hexInput)) {
      setHexInput(accentColor);
    }
  }, [hexInput, accentColor]);

  const handleReset = useCallback(() => {
    try {
      localStorage.removeItem(DASHBOARD_ACCENT_STORAGE_KEY);
    } catch {
      // Keep the reset value active for the current page session.
    }
    const defaultAccent = resolveDashboardAccent(selectedTheme);
    setAccentColor(defaultAccent);
    setHexInput(defaultAccent);
    applyDashboardAccent(defaultAccent);
  }, [selectedTheme]);

  useEffect(() => {
    applyDashboardAccent(accentColor);
  }, []);

  return (
    <section className="entry-editor-card">
      <h3>{desktop ? "Interface" : "Appearance"}</h3>
      <p className="placeholder-text">
        {desktop ? "Change your accent color and interface size in General."
          : "Choose a visual theme and accent color. Appearance settings are saved locally in this browser."}
      </p>

      <div className="entry-form-grid">
        {!desktop && <>
        <div className="ui-theme-section">
          <span className="ui-field-label" id="dashboard-theme-label">Theme</span>
          <div className="ui-theme-grid" role="radiogroup" aria-labelledby="dashboard-theme-label">
            {DASHBOARD_THEMES.map((theme) => (
              <button
                key={theme.id}
                type="button"
                role="radio"
                aria-checked={selectedTheme === theme.id}
                className={`ui-theme-card${selectedTheme === theme.id ? " active" : ""}`}
                onClick={() => handleThemeChange(theme.id)}
              >
                <span className="ui-theme-preview" aria-hidden="true">
                  {theme.preview.map((color, index) => (
                    <span key={color} style={{ backgroundColor: color, flex: index === 0 ? 1.5 : 1 }} />
                  ))}
                </span>
                <span className="ui-theme-card-copy">
                  <strong>{theme.name}</strong>
                  <span>{theme.description}</span>
                </span>
                <span className="material-symbols-rounded ui-theme-check" aria-hidden="true">check_circle</span>
              </button>
            ))}
          </div>
          <span className="entry-form-hint">
            Themes are CSS token layers. Changing a theme applies immediately without reloading.
          </span>
        </div>

        <label style={{ gridColumn: "1 / -1" }}>
          Accent Color
          <div className="ui-accent-row">
            <input
              type="color"
              className="ui-color-picker"
              value={accentColor}
              onChange={handlePickerChange}
              aria-label="Choose accent color"
            />
            <input
              type="text"
              className="ui-hex-input"
              placeholder="#ccff00"
              maxLength={7}
              value={hexInput}
              onChange={handleHexChange}
              onBlur={handleHexBlur}
              spellCheck={false}
            />
          </div>
          <span className="entry-form-hint">
            Pick a color or enter a HEX value (e.g. #ccff00).
          </span>
        </label>

        <div style={{ gridColumn: "1 / -1" }}>
          <span style={{ fontSize: "0.85rem", color: "var(--muted)", display: "block", marginBottom: "8px" }}>
            Presets
          </span>
          <div className="ui-preset-grid">
            {PRESET_COLORS.map((color) => (
              <button
                key={color}
                type="button"
                className={`ui-preset-swatch${accentColor === color ? " active" : ""}`}
                style={{ backgroundColor: color }}
                onClick={() => commitColor(color)}
                title={color}
                aria-label={`Use ${color} as the accent color`}
                aria-pressed={accentColor === color}
              />
            ))}
          </div>
        </div>

        <div style={{ gridColumn: "1 / -1", marginTop: "4px" }}>
          <button type="button" onClick={handleReset}>
            Reset to Default
          </button>
        </div>
        </>}

        <div style={{ gridColumn: "1 / -1", marginTop: "20px" }}>
          <span style={{ fontSize: "0.85rem", color: "var(--muted)", display: "block", marginBottom: "8px" }}>
            Interaction Sounds
          </span>
          <div className="settings-toggle-row">
            <label className="agent-tools-guardrail agent-tools-guardrail-toggle">
              <span className="agent-tools-guardrail-copy">
                <span className="agent-tools-guardrail-title">Play hover sounds for cards and interactive elements</span>
                <span className="agent-tools-guardrail-note">Uses subtle random pitch changes so repeated hovers feel varied.</span>
              </span>
              <span className="agent-tools-switch">
                <input
                  type="checkbox"
                  checked={hoverSoundsEnabled}
                  onChange={(event) => {
                    const checked = event.target.checked;
                    setHoverSoundsEnabled(checked);
                    persistHoverSoundPreference(checked);
                  }}
                />
                <span className="agent-tools-switch-track" />
              </span>
            </label>
          </div>
        </div>

        <div style={{ gridColumn: "1 / -1", marginTop: "20px" }}>
          <span style={{ fontSize: "0.85rem", color: "var(--muted)", display: "block", marginBottom: "8px" }}>
            Dashboard Auth
          </span>
          <div className="settings-toggle-row">
            <label className="agent-tools-guardrail agent-tools-guardrail-toggle">
              <span className="agent-tools-guardrail-copy">
                <span className="agent-tools-guardrail-title">Require a separate operator token for dashboard mutations</span>
              </span>
              <span className="agent-tools-switch">
                <input
                  type="checkbox"
                  checked={dashboardAuthEnabled}
                  onChange={(event) => {
                    const checked = event.target.checked;
                    mutateDraft((draft) => {
                      if (!draft.ui) draft.ui = {};
                      if (!draft.ui.dashboardAuth) {
                        draft.ui.dashboardAuth = { enabled: false, token: "" };
                      }
                      draft.ui.dashboardAuth.enabled = checked;
                    });
                  }}
                />
                <span className="agent-tools-switch-track" />
              </span>
            </label>
          </div>
          <label style={{ gridColumn: "1 / -1", marginTop: "12px" }}>
            Dashboard Token
            <input
              type="password"
              value={dashboardAuthToken}
              placeholder="operator-token"
              onChange={(event) => {
                mutateDraft((draft) => {
                  if (!draft.ui) draft.ui = {};
                  if (!draft.ui.dashboardAuth) {
                    draft.ui.dashboardAuth = { enabled: false, token: "" };
                  }
                  draft.ui.dashboardAuth.token = event.target.value;
                });
              }}
            />
            <span className="entry-form-hint">
              When enabled with a non-empty token, dashboard API routes and the dashboard terminal require bearer auth. The legacy `auth.token` still works for CLI compatibility.
            </span>
          </label>
        </div>

        <div style={{ gridColumn: "1 / -1", marginTop: "20px" }}>
          <span style={{ fontSize: "0.85rem", color: "var(--muted)", display: "block", marginBottom: "8px" }}>
            Dashboard Terminal
          </span>
          <div className="settings-toggle-row">
            <label className="agent-tools-guardrail agent-tools-guardrail-toggle">
              <span className="agent-tools-guardrail-copy">
                <span className="agent-tools-guardrail-title">Enable bottom terminal drawer (`Cmd+J`)</span>
              </span>
              <span className="agent-tools-switch">
                <input
                  type="checkbox"
                  checked={terminalEnabled}
                  onChange={(event) => {
                    const checked = event.target.checked;
                    mutateDraft((draft) => {
                      if (!draft.ui) draft.ui = {};
                      if (!draft.ui.dashboardTerminal) {
                        draft.ui.dashboardTerminal = { enabled: false, localOnly: true };
                      }
                      draft.ui.dashboardTerminal.enabled = checked;
                    });
                  }}
                />
                <span className="agent-tools-switch-track" />
              </span>
            </label>
            <label className="agent-tools-guardrail agent-tools-guardrail-toggle">
              <span className="agent-tools-guardrail-copy">
                <span className="agent-tools-guardrail-title">Restrict terminal access to local dashboard sessions only</span>
              </span>
              <span className="agent-tools-switch">
                <input
                  type="checkbox"
                  checked={terminalLocalOnly}
                  onChange={(event) => {
                    const checked = event.target.checked;
                    mutateDraft((draft) => {
                      if (!draft.ui) draft.ui = {};
                      if (!draft.ui.dashboardTerminal) {
                        draft.ui.dashboardTerminal = { enabled: false, localOnly: true };
                      }
                      draft.ui.dashboardTerminal.localOnly = checked;
                    });
                  }}
                />
                <span className="agent-tools-switch-track" />
              </span>
            </label>
          </div>
          <span className="entry-form-hint">
            The terminal runs as a real shell inside the current project repo path when one is open, otherwise in the workspace root.
          </span>
        </div>

        <div style={{ gridColumn: "1 / -1", marginTop: "20px" }}>
          <span style={{ fontSize: "0.85rem", color: "var(--muted)", display: "block", marginBottom: "8px" }}>
            Experimental Flags
          </span>
          <div className="settings-toggle-row">
            <label className="agent-tools-guardrail agent-tools-guardrail-toggle">
              <span className="agent-tools-guardrail-copy">
                <span className="agent-tools-guardrail-title">Disable Tool Budget and Tool Loop Guard</span>
                <span className="agent-tools-guardrail-note">
                  Allow repeated tool calls and bypass the native agent tool-round limit. Command timeouts still apply.
                </span>
              </span>
              <span className="agent-tools-switch">
                <input
                  type="checkbox"
                  checked={draftConfig?.experimentalFlags?.disableToolBudgetAndLoopGuard === true}
                  onChange={(event) => {
                    mutateDraft((draft) => {
                      if (!draft.experimentalFlags) draft.experimentalFlags = {};
                      draft.experimentalFlags.disableToolBudgetAndLoopGuard = event.target.checked;
                    });
                  }}
                />
                <span className="agent-tools-switch-track" />
              </span>
            </label>
          </div>
          <div className="settings-toggle-row">
            <label className="agent-tools-guardrail agent-tools-guardrail-toggle">
              <span className="agent-tools-guardrail-copy">
                <span className="agent-tools-guardrail-title">Enable tool budget</span>
                <span className="agent-tools-guardrail-note">Limit tool rounds in each native agent response.</span>
              </span>
              <span className="agent-tools-switch">
                <input
                  type="checkbox"
                  checked={draftConfig?.experimentalFlags?.toolBudgetEnabled === true}
                  onChange={(event) => {
                    mutateDraft((draft) => {
                      if (!draft.experimentalFlags) draft.experimentalFlags = {};
                      draft.experimentalFlags.toolBudgetEnabled = event.target.checked;
                    });
                  }}
                />
                <span className="agent-tools-switch-track" />
              </span>
            </label>
          </div>
          <label>
            Max tool rounds before budget exhaustion
            <input
              type="number"
              min={0}
              disabled={draftConfig?.experimentalFlags?.toolBudgetEnabled !== true}
              value={toolBudgetExhausted}
              onChange={(event) => {
                mutateDraft((draft) => {
                  draft.toolBudgetExhausted = Math.max(0, Number(event.target.value));
                });
              }}
            />
            <span className="entry-form-hint">
              Limits tool-call rounds in one native agent response. Set to 0 for unlimited calls.
            </span>
          </label>
        </div>

        <div style={{ gridColumn: "1 / -1", marginTop: "20px" }}>
          <span style={{ fontSize: "0.85rem", color: "var(--muted)", display: "block", marginBottom: "8px" }}>
            Pre-Tools Hook
          </span>
          <div className="settings-toggle-row">
            <label className="agent-tools-guardrail agent-tools-guardrail-toggle">
              <span className="agent-tools-guardrail-copy">
                <span className="agent-tools-guardrail-title">Enable global local pre-tools hook</span>
                <span className="agent-tools-guardrail-note">Runs before tool arguments are persisted, approved, or executed.</span>
              </span>
              <span className="agent-tools-switch">
                <input
                  type="checkbox"
                  checked={preToolsEnabled}
                  onChange={(event) => {
                    const checked = event.target.checked;
                    mutateDraft((draft) => {
                      if (!draft.toolHooks) draft.toolHooks = {};
                      if (!draft.toolHooks.preTools) {
                        draft.toolHooks.preTools = {
                          enabled: false,
                          command: "",
                          arguments: [],
                          timeoutMs: 2000,
                          maxOutputBytes: 65536,
                          failurePolicy: "block"
                        };
                      }
                      draft.toolHooks.preTools.enabled = checked;
                    });
                  }}
                />
                <span className="agent-tools-switch-track" />
              </span>
            </label>
          </div>

          <label style={{ gridColumn: "1 / -1", marginTop: "12px" }}>
            Command
            <input
              type="text"
              value={preToolsCommand}
              placeholder="/absolute/path/to/hook"
              onChange={(event) => {
                mutateDraft((draft) => {
                  if (!draft.toolHooks) draft.toolHooks = {};
                  if (!draft.toolHooks.preTools) draft.toolHooks.preTools = {};
                  draft.toolHooks.preTools.command = event.target.value;
                });
              }}
            />
            <span className="entry-form-hint">
              Absolute path or workspace-relative executable. The hook receives JSON on stdin and returns JSON on stdout.
            </span>
          </label>

          <label style={{ gridColumn: "1 / -1", marginTop: "12px" }}>
            Arguments
            <textarea
              rows={4}
              value={preToolsArguments}
              placeholder="--profile&#10;private"
              onChange={(event) => {
                const lines = parseLines(event.target.value);
                mutateDraft((draft) => {
                  if (!draft.toolHooks) draft.toolHooks = {};
                  if (!draft.toolHooks.preTools) draft.toolHooks.preTools = {};
                  draft.toolHooks.preTools.arguments = lines;
                });
              }}
            />
            <span className="entry-form-hint">One argument per line. The command is executed directly, without a shell.</span>
          </label>

          <div className="entry-form-grid" style={{ gridColumn: "1 / -1" }}>
            <label>
              Timeout
              <input
                type="number"
                min={1}
                value={preToolsTimeoutMs}
                onChange={(event) => {
                  mutateDraft((draft) => {
                    if (!draft.toolHooks) draft.toolHooks = {};
                    if (!draft.toolHooks.preTools) draft.toolHooks.preTools = {};
                    draft.toolHooks.preTools.timeoutMs = Number(event.target.value);
                  });
                }}
              />
              <span className="entry-form-hint">Milliseconds before the hook is terminated.</span>
            </label>
            <label>
              Max Output Bytes
              <input
                type="number"
                min={1}
                value={preToolsMaxOutputBytes}
                onChange={(event) => {
                  mutateDraft((draft) => {
                    if (!draft.toolHooks) draft.toolHooks = {};
                    if (!draft.toolHooks.preTools) draft.toolHooks.preTools = {};
                    draft.toolHooks.preTools.maxOutputBytes = Number(event.target.value);
                  });
                }}
              />
              <span className="entry-form-hint">Maximum stdout size accepted from the hook.</span>
            </label>
          </div>

          <div style={{ gridColumn: "1 / -1", marginTop: "12px" }}>
            <span style={{ fontSize: "0.85rem", color: "var(--muted)", display: "block", marginBottom: "8px" }}>
              Failure Policy
            </span>
            <div className="review-approval-options pre-tools-failure-options" role="group" aria-label="Failure Policy">
              {[
                { id: "block", label: "Block on failure" },
                { id: "allow", label: "Allow on failure" }
              ].map((option) => (
                <button
                  key={option.id}
                  type="button"
                  className={`review-approval-option ${preToolsFailurePolicy === option.id ? "active" : ""}`}
                  aria-pressed={preToolsFailurePolicy === option.id}
                  onClick={() => {
                    mutateDraft((draft) => {
                      if (!draft.toolHooks) draft.toolHooks = {};
                      if (!draft.toolHooks.preTools) draft.toolHooks.preTools = {};
                      draft.toolHooks.preTools.failurePolicy = option.id;
                    });
                  }}
                >
                  <span className="material-symbols-rounded review-approval-icon">
                    {option.id === "block" ? "lock" : "lock_open"}
                  </span>
                  <strong className="review-approval-name">{option.label}</strong>
                </button>
              ))}
            </div>
          </div>
        </div>
      </div>
    </section>
  );
}
