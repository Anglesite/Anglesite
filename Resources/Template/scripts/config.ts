import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";

export function readConfigFromString(content: string, key: string): string | undefined {
  const safeKey = key.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  return content.match(new RegExp(`^${safeKey}=(.+)$`, "m"))?.[1]?.trim();
}

const _defaultConfigPath = resolve(process.cwd(), ".site-config");
let _cache: Record<string, string> | null = null;

/**
 * The site's `.site-config` as it was when the server bundle was built, for code that renders on
 * request in a Worker, which has no site files to read (#2133). An EmDash site's Astro config
 * defines it; anywhere else it is undefined and the file is read instead.
 */
declare const __ANGLESITE_SITE_CONFIG__: string | undefined;

function bundledConfig(): string | undefined {
  return typeof __ANGLESITE_SITE_CONFIG__ === "string" ? __ANGLESITE_SITE_CONFIG__ : undefined;
}

function loadDefaultConfig(): Record<string, string> {
  if (_cache !== null) return _cache;
  const result: Record<string, string> = {};
  const content = existsSync(_defaultConfigPath) ? readFileSync(_defaultConfigPath, "utf-8") : bundledConfig();
  if (content !== undefined) {
    for (const line of content.split("\n")) {
      const eq = line.indexOf("=");
      if (eq > 0) {
        const k = line.slice(0, eq).trim();
        const v = line.slice(eq + 1).trim();
        if (k) result[k] = v;
      }
    }
  }
  _cache = result;
  return _cache;
}

export function readConfig(
  key: string,
  configPath?: string,
): string | undefined {
  if (configPath !== undefined && configPath !== _defaultConfigPath) {
    if (!existsSync(configPath)) return undefined;
    return readConfigFromString(readFileSync(configPath, "utf-8"), key);
  }
  return loadDefaultConfig()[key];
}

/** Applies the "en" fallback used by {@link siteLang}; split out so the default is unit-testable
 * without touching disk. */
export function resolveLang(value: string | undefined): string {
  return value?.trim() || "en";
}

/**
 * The site's BCP 47 language tag for `<html lang>` (WCAG 2.2 SC 3.1.1). Falls back to "en" for a
 * site scaffolded before this key existed, or with `LANG` cleared by hand.
 */
export function siteLang(): string {
  return resolveLang(readConfig("LANG"));
}

/** Applies the UTC fallback used by {@link siteTimeZone}, also for a name that isn't a time zone:
 * `Intl` throws on one, which would stop the build. */
export function resolveTimeZone(value: string | undefined): string {
  const name = value?.trim();
  if (!name) return "UTC";
  try {
    return new Intl.DateTimeFormat("en-US", { timeZone: name }).resolvedOptions().timeZone;
  } catch {
    return "UTC";
  }
}

/**
 * The time zone that the site's visitors read an event's times in, for example
 * `America/Los_Angeles`. The app writes it on a new site, from the owner's Mac. UTC on a site from
 * before this key existed, so a time on a page always names its time zone.
 */
export function siteTimeZone(): string {
  return resolveTimeZone(readConfig("TIME_ZONE"));
}

// Config values are free-form strings, but the booking/donation widgets accept a
// closed set of provider literals. These narrow at runtime so an unrecognized
// `.site-config` value (e.g. a typo) becomes `undefined` — which the widgets
// render as "nothing" — instead of being cast straight through and silently
// mismatching the widget's expected provider.

export type BookingProvider = "cal" | "calendly";
export type DonationsProvider = "stripe" | "liberapay" | "github-sponsors" | "funraise" | "other";
export type ContactProvider = "cloudflare" | "formspree" | "mailto";
export type TrackingProvider = "plausible" | "fathom" | "ga4";
export type PodcastProvider = "spotify" | "transistor";
export type BuyButtonProvider = "stripe" | "polar";

export function asBookingProvider(
  value: string | undefined,
): BookingProvider | undefined {
  return value === "cal" || value === "calendly" ? value : undefined;
}

export function asDonationsProvider(
  value: string | undefined,
): DonationsProvider | undefined {
  return value === "stripe" || value === "liberapay" || value === "github-sponsors" || value === "funraise" || value === "other"
    ? value
    : undefined;
}

/**
 * The Funraise form of the donation page (#2943), or `undefined` when the site has none. The two IDs go
 * into an address and into the page, so only their exact shapes count.
 */
export function funraiseForm(read: (key: string) => string | undefined = readConfig): { org: string; form: string } | undefined {
  const org = read("DONATIONS_FUNRAISE_ORG")?.trim() ?? "";
  const form = read("DONATIONS_FUNRAISE_FORM")?.trim() ?? "";
  if (read("DONATIONS_PROVIDER") !== "funraise") return undefined;
  return /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(org) && /^\d{1,10}$/.test(form) ? { org, form } : undefined;
}

export function asContactProvider(
  value: string | undefined,
): ContactProvider | undefined {
  return value === "cloudflare" || value === "formspree" || value === "mailto" ? value : undefined;
}

export function asTrackingProvider(
  value: string | undefined,
): TrackingProvider | undefined {
  return value === "plausible" || value === "fathom" || value === "ga4" ? value : undefined;
}

export function asPodcastProvider(
  value: string | undefined,
): PodcastProvider | undefined {
  return value === "spotify" || value === "transistor" ? value : undefined;
}

export function asBuyButtonProvider(
  value: string | undefined,
): BuyButtonProvider | undefined {
  return value === "stripe" || value === "polar" ? value : undefined;
}
