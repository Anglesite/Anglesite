// @vitest-environment jsdom
import { describe, it, expect, beforeEach, vi } from "vitest";
import { ANNOUNCER_ATTR, ensureAnnouncer, showToast, TOAST_CLASS } from "../../src/host/toast.js";

describe("showToast", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    document.body.innerHTML = "";
  });

  it("mounts a toast element with the given text", () => {
    showToast("Hello toast");
    const el = document.querySelector(`.${TOAST_CLASS}`);
    expect(el).toBeTruthy();
    expect(el?.textContent).toBe("Hello toast");
  });

  it("auto-dismisses after the default 4 seconds", () => {
    showToast("bye");
    expect(document.querySelector(`.${TOAST_CLASS}`)).toBeTruthy();
    vi.advanceTimersByTime(4000);
    expect(document.querySelector(`.${TOAST_CLASS}`)).toBeNull();
  });

  it("stacks: a second showToast appends another element", () => {
    showToast("one");
    showToast("two");
    expect(document.querySelectorAll(`.${TOAST_CLASS}`).length).toBe(2);
  });

  it("speaks each toast through a polite live region, and hides the toast itself from VoiceOver", () => {
    showToast("Saved");
    const region = document.querySelector(`[${ANNOUNCER_ATTR}]`);
    expect(region?.getAttribute("role")).toBe("status");
    expect(region?.getAttribute("aria-live")).toBe("polite");
    expect(region?.textContent).toBe("Saved");
    expect(document.querySelector(`.${TOAST_CLASS}`)?.getAttribute("aria-hidden")).toBe("true");
  });

  it("keeps one live region, and it outlives the toast", () => {
    const early = ensureAnnouncer();
    showToast("one");
    showToast("two");
    expect(document.querySelectorAll(`[${ANNOUNCER_ATTR}]`)).toHaveLength(1);
    expect(early.textContent).toBe("two");
    vi.advanceTimersByTime(4000);
    expect(document.querySelector(`[${ANNOUNCER_ATTR}]`)).toBe(early);
  });
});
