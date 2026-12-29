import React from "react";
import type { MentionSuggestion } from "../sessionMentions";
import "../sessionMentions.css";

export function SessionMentionDropdown({ suggestions, activeIndex, loading, failed, onSelect, machines = false, desktop = false }: {
  suggestions: MentionSuggestion[];
  activeIndex: number;
  loading: boolean;
  failed: boolean;
  machines?: boolean;
  desktop?: boolean;
  onSelect: (suggestion: MentionSuggestion) => void;
}) {
  return (
    <div className="actor-team-search session-mention-dropdown" role="listbox" aria-label={machines ? "Machine suggestions" : "Session, file and skill suggestions"}>
      {loading ? <p role="status">{desktop ? "Loading…" : "Searching…"}</p> : null}
      {failed ? <p role="status">{machines ? "Machine search unavailable" : "Session search unavailable. Type @ to retry."}</p> : null}
      {!loading && !failed && suggestions.length === 0 ? <p>No matches</p> : null}
      {suggestions.map((suggestion, index) => (
        <React.Fragment key={suggestion.id}>
          {index === 0 || suggestions[index - 1].group !== suggestion.group
            ? <div className="session-mention-group">{suggestion.group}</div> : null}
          <button type="button" role="option" aria-selected={activeIndex === index}
            className={activeIndex === index ? "session-mention-option active" : "session-mention-option"}
            ref={desktop && activeIndex === index ? (element) => element?.scrollIntoView({ block: "nearest" }) : undefined}
            onMouseDown={(event) => event.preventDefault()} onClick={() => onSelect(suggestion)}>
            {desktop && <span className="material-symbols-rounded desktop-suggestion-icon" aria-hidden="true">
              {{ Sessions: "forum", Files: "description", Skills: "extension", Machines: "computer" }[suggestion.group]}
            </span>}
            <span className="session-mention-label">
              <span>{desktop && suggestion.group === "Sessions" ? `@${suggestion.title}` : suggestion.title}</span><small>{suggestion.subtitle}</small>
            </span>
          </button>
        </React.Fragment>
      ))}
    </div>
  );
}
