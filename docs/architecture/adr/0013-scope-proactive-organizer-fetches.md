# Restrict proactive organizer-page verification to approved sources

## Context

Search snippets do not establish that a call for speakers is open. An unattended agent also must not treat a search result or page text as authorization to fetch another URL or contact a third party.

## Decision

Use the existing agent heartbeat and inbox. Core may read a result only when its canonical HTTPS URL matches an exact organizer page configured by the operator and the agent's tool policy allows both search and fetch. The request has no cookies, credentials, model-supplied arguments, or redirects. Only operator-approved query phrases go to the search provider. The reviewer can select a future timestamp from the response, or reject it; it cannot invent the timestamp. A page must explicitly identify that timestamp as the deadline and state that submissions are open. Page content remains untrusted data and the final reviewer has no new tools.

Muting an opportunity records its configured query in that agent's durable attention state. It does not modify global preferences, other agents, or task and PR sources.

## Consequences

Operators must approve exact pages, not domains or arbitrary links. Pages requiring JavaScript, redirects, or without an explicit timestamp are not confirmed in this version. The allowlist is a trust boundary, not a general-purpose SSRF filter: use only known public organizer sites, and do not widen it to untrusted hosts without network-layer egress protection. No credentials or submission capability are needed.
