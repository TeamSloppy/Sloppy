import test from "node:test";
import assert from "node:assert/strict";
import { destination, website } from "../src/browser/address.mjs";

test("Browser address field resolves bare sites, loopback and searches", () => {
  assert.equal(destination("example.org/a"), "https://example.org/a");
  assert.equal(destination("127.0.0.1:8123/demo"), "http://127.0.0.1:8123/demo");
  assert.equal(destination("localhost:8123"), "http://localhost:8123/");
  assert.equal(destination("[::1]:8080"), "http://[::1]:8080/");
  assert.equal(new URL(destination("hello & world")).searchParams.get("q"), "hello & world");
});

test("Sites are restricted to ordinary web URLs and have no app scheme", () => {
  for (const address of ["", "file:///tmp/test", "sloppy-desktop://connection/", "javascript:alert(1)", "https://user:pass@example.org", "data:text/html,test"]) {
    assert.equal(website(address), null);
    assert.equal(destination(address), null);
  }
});
