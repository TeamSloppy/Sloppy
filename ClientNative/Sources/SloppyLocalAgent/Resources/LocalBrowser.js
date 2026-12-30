// Called only in the isolated local-agent WKContentWorld. "command" is a typed
// WKWebView argument. No user text, model output or page script is evaluated as code.
const run = () => {
  const fail = error => ({error});
  const state = globalThis.__sloppyForm ||= {nodes: new Map(), pending: null};
  const here = location.href;
  if (here !== command.url || !document.body) return fail("changed");
  const visible = node => {
    if (!node.isConnected || !node.getClientRects().length ||
        node.closest('[inert],[hidden],[aria-hidden="true"]')) return false;
    const style = getComputedStyle(node);
    const rect = node.getBoundingClientRect();
    return style.visibility === "visible" && style.display !== "none" &&
           Number(style.opacity) > 0 && rect.width > 0 && rect.height > 0;
  };
  const clean = (s, n = 160) => String(s || "").replace(/\s+/g, " ").trim().slice(0, n);
  const words = (node, max) => {
    if (!node) return "";
    const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
    let output = "", current, visits = 0;
    while ((current = walker.nextNode()) && visits++ < 25000 && output.length < max) {
      const parent = current.parentElement;
      if (!parent || parent.closest("script,style,noscript,textarea,select,input,[contenteditable],[hidden],[aria-hidden=true]")) continue;
      if (current.nodeValue.trim() && visible(parent)) output += clean(current.nodeValue, 2000) + " ";
    }
    return output.trim().slice(0, max);
  };
  const label = node => clean(node.getAttribute("aria-label") ||
    (node.getAttribute("aria-labelledby") || "").split(/\s+/).map(id => words(document.getElementById(id), 160)).join(" ").trim() ||
    words(node.labels?.[0], 160) || node.placeholder || words(node, 160) ||
    (node.type === "submit" ? node.value : "") || node.name || node.id || node.localName);
  const type = node => node.localName === "input" || node.localName === "button" ? node.type : node.localName;
  const protectedField = node => {
    if (node.matches("a,button,input[type=submit],input[type=button]")) return false;
    const purpose = [node.getAttribute("autocomplete"), node.id, node.name, node.placeholder, label(node)].join(" ");
    return node.type === "password" || node.type === "file" ||
      /(?:cc-|password|passcode|secret|one[-_ ]?time|otp\b|cvc|cvv|credit[-_ ]?card|card[-_ ]?(?:number|expiry)|webauthn|verification[-_ ]?code|security[-_ ]?code|passport|social[-_ ]?security|\bpin\b|\bssn\b|парол|паспорт|номер\s*карт|код\s*(?:подтверждения|из смс)|одноразов|暗証番号|パスワード|認証コード)/i.test(purpose);
  };
  const disabled = node => node.matches(":disabled,[aria-disabled=true]") || node.readOnly === true;
  const canFill = node => node.matches("textarea,select,input") &&
    !node.multiple && !["file","password","hidden","image","button","submit","reset","color","range"].includes(type(node));
  const destination = node => node.href || node.getAttribute("formaction") && node.formAction || node.form?.action || here;
  const fingerprint = node => JSON.stringify([type(node), label(node), node.name, node.id,
    destination(node), node.form?.method, node.autocomplete, node.required, disabled(node),
    node.options ? Array.from(node.options, o => [o.label, o.value, o.disabled]) : null]);
  const lookup = ref => {
    const row = state.nodes.get(ref);
    if (!row || row.url !== here || !visible(row.node) || disabled(row.node) ||
        row.print !== fingerprint(row.node)) return null;
    return row.node;
  };
  const safeURL = value => {
    try {
      const u = new URL(value, here);
      if (u.protocol !== "https:" && u.protocol !== "http:") return "";
      return u.origin + u.pathname;
    } catch { return ""; }
  };
  const focus = node => {
    node.scrollIntoView({block: "center", inline: "center", behavior: "instant"});
    const r = node.getBoundingClientRect();
    const x = Math.max(0, Math.min(innerWidth - 1, r.x + r.width / 2));
    const y = Math.max(0, Math.min(innerHeight - 1, r.y + r.height / 2));
    const top = document.elementFromPoint(x, y);
    return top && (node === top || node.contains(top));
  };
  const read = () => {
    state.nodes.clear();
    state.pending = null;
    const controls = [];
    const elements = document.querySelectorAll("input:not([type=hidden]),textarea,select,button,a[href],[role=button],[role=link]");
    let visited = 0;
    const ordered = [...elements].slice(0, 2500).sort((a,b) => Number(a.matches("a")) - Number(b.matches("a")));
    for (const node of ordered) {
      if (!visible(node) || visited >= 120) continue;
      const isProtected = protectedField(node);
      const ref = command.token + "-" + (++visited);
      const item = {ref, label:label(node), type:type(node), disabled:disabled(node),
                    required:!!node.required, manual:isProtected, fillable:canFill(node) && !isProtected};
      if (!isProtected && item.fillable) {
        if (node.options) item.options = Array.from(node.options).filter(o => !o.disabled).slice(0,100).map(o => clean(o.label));
        if (node.type === "checkbox" || node.type === "radio") item.checked = node.checked;
        else item.filled = !!node.value;
        item.invalid = node.validity ? !node.validity.valid : false;
      }
      if (node.href) item.url = safeURL(node.href);
      controls.push(item);
      if (!isProtected) state.nodes.set(ref, {node, url:here, print:fingerprint(node)});
    }
    const offset = command.offset || 0;
    const body = words(document.body, offset + 8001);
    return {title:clean(document.title), url:safeURL(here), text:body.slice(offset, offset + 8000),
            next:body.length > offset + 8000 ? offset + 8000 : null, controls,
            frames:document.querySelectorAll("iframe").length};
  };
  if (command.operation === "read") return read();
  if (command.operation === "scroll") {
    const target = command.ref && lookup(command.ref);
    if (command.ref && !target) return fail("changed");
    if (target) target.scrollIntoView({block:"center", behavior:"instant"});
    else window.scrollBy({top:command.pixels, behavior:"instant"});
    return {ok:true};
  }
  if (command.operation === "find") {
    const q = command.query.toLowerCase();
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    let current, visited = 0;
    while ((current = walker.nextNode()) && ++visited <= 25000) {
      const p = current.parentElement;
      if (p && !p.closest("script,style,noscript,textarea,select,input,[contenteditable]") &&
          visible(p) && current.nodeValue.toLowerCase().includes(q)) {
        p.scrollIntoView({block:"center", behavior:"instant"});
        return {found:true, text:clean(current.nodeValue,400)};
      }
    }
    return {found:false};
  }
  if (command.operation === "cancel") {
    if (state.pending?.token === command.token) state.pending = null;
    return {ok:true};
  }
  if (command.operation === "preview") {
    state.pending = null;
    const fields = command.fields;
    const click = command.click;
    if (!Array.isArray(fields) || !fields.length || fields.length > 20 || (click && fields.length !== 1)) return fail("invalid");
    const seen = new Set(), operations = [], lines = [];
    for (const field of fields) {
      const node = lookup(field.ref);
      if (!node || seen.has(node)) return fail("changed");
      seen.add(node);
      if (protectedField(node)) return fail("sensitive");
      const address = destination(node);
      if (!safeURL(address)) return fail("manual");
      if (click) {
        if (!node.matches("button,a[href],[role=button],[role=link],input[type=submit],input[type=button]") ||
            node.type === "reset" || node.hasAttribute("download")) return fail("manual");
        lines.push(label(node) + "\n" + safeURL(address));
      } else {
        if (!canFill(node) || typeof field.value !== "string" || field.value.length > 5000) return fail("invalid");
        if (node.maxLength >= 0 && field.value.length > node.maxLength) return fail("invalid");
        if (["checkbox","radio"].includes(node.type) && !["true","false"].includes(field.value)) return fail("invalid");
        if (node.type === "radio" && field.value !== "true") return fail("invalid");
        if (node.options) {
          const options = Array.from(node.options).filter(o => clean(o.label) === field.value && !o.matches(":disabled"));
          if (options.length !== 1) return fail("invalid");
          field.choice = options[0].index;
        }
        lines.push(label(node) + " → " + field.value + (new URL(address).origin !== location.origin ? "\n" + safeURL(address) : ""));
      }
      operations.push({node, field, before:node.value, checked:node.checked});
    }
    if (!focus(operations[0].node)) return fail("manual");
    state.pending = {token:command.token, operations, click, url:here};
    return {review:lines.join("\n\n")};
  }
  if (command.operation !== "apply") return fail("invalid");
  const plan = state.pending;
  state.pending = null;
  if (!plan || plan.token !== command.token || plan.url !== here) return fail("changed");
  const matches = op => lookup(op.field.ref) === op.node && !protectedField(op.node) &&
    op.before === op.node.value && op.checked === op.node.checked;
  if (!plan.operations.every(matches)) return fail("changed");
  if (plan.click) {
    const node = plan.operations[0].node;
    if (!focus(node)) return fail("manual");
    state.nodes.clear();
    node.click();
    return {activated:true, instructions:"Use browser.read to verify the result."};
  }
  let applied = 0;
  const stopSubmit = event => event.preventDefault();
  document.addEventListener("submit", stopSubmit, true);
  try {
    for (const op of plan.operations) {
      const {node,field} = op;
      if (location.href !== here || !matches(op) || !focus(node)) break;
      const property = node.options ? "selectedIndex" : ["checkbox","radio"].includes(node.type) ? "checked" : "value";
      const next = property === "checked" ? field.value === "true" : property === "selectedIndex" ? field.choice : field.value;
      const proto = node.options ? HTMLSelectElement.prototype :
                    node.localName === "textarea" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
      Object.getOwnPropertyDescriptor(proto,property).set.call(node,next);
      node.dispatchEvent(new Event("input",{bubbles:true, composed:true}));
      node.dispatchEvent(new Event("change",{bubbles:true}));
      if (node[property] !== next || !node.isConnected) break;
      applied++;
    }
  } finally {
    document.removeEventListener("submit",stopSubmit,true);
    state.nodes.clear();
  }
  return {filled:applied, requested:plan.operations.length, submitted:false,
          instructions:"Read again to check fields and validation. Do not retry blindly."};
};
return JSON.stringify(run());
