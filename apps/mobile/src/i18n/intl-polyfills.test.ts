/**
 * intl-polyfills patches Intl.PluralRules.select everywhere and, on Android,
 * localeCompare and the Date locale methods. These rows pin the cache keys,
 * the bypasses and the date defaults so a rewrite cannot silently drop them.
 */

import { afterEach, describe, expect, it, vi } from "vite-plus/test";

const platform = vi.hoisted(() => ({ os: "ios" as "ios" | "android" }));

vi.mock("react-native", () => ({
  Platform: {
    get OS() {
      return platform.os;
    },
  },
}));

// The real FormatJS polyfills would replace Intl.PluralRules, hiding the underlying select.
vi.mock("@formatjs/intl-getcanonicallocales/polyfill", () => ({}));
vi.mock("@formatjs/intl-locale/polyfill", () => ({}));
vi.mock("@formatjs/intl-displaynames/polyfill-force", () => ({}));
vi.mock("@formatjs/intl-displaynames/locale-data/en", () => ({}));
vi.mock("@formatjs/intl-pluralrules/polyfill-force", () => ({}));
vi.mock("@formatjs/intl-pluralrules/locale-data/en", () => ({}));

const originals = {
  select: Intl.PluralRules.prototype.select,
  localeCompare: String.prototype.localeCompare,
  toLocaleString: Date.prototype.toLocaleString,
  toLocaleDateString: Date.prototype.toLocaleDateString,
  toLocaleTimeString: Date.prototype.toLocaleTimeString,
};

const originalCollatorCompare = Object.getOwnPropertyDescriptor(
  Intl.Collator.prototype,
  "compare",
)!;
const OriginalDateTimeFormat = Intl.DateTimeFormat;

async function loadPolyfills(os: "ios" | "android") {
  platform.os = os;
  vi.resetModules();
  await import("./intl-polyfills");
}

function spyOnSelect() {
  const underlying = vi.fn(function (this: Intl.PluralRules, value: number) {
    return originals.select.call(this, value);
  });
  Intl.PluralRules.prototype.select = underlying as unknown as typeof originals.select;
  return underlying;
}

function recordDateTimeFormat() {
  const created: Intl.DateTimeFormat[] = [];
  function RecordingDateTimeFormat(
    locales?: Intl.LocalesArgument,
    options?: Intl.DateTimeFormatOptions,
  ) {
    const formatter = new OriginalDateTimeFormat(locales, options);
    created.push(formatter);
    return formatter;
  }
  Intl.DateTimeFormat = RecordingDateTimeFormat as unknown as typeof Intl.DateTimeFormat;
  return created;
}

function withoutTimeZone<T>(run: () => T): T {
  const previous = process.env.TZ;
  process.env.TZ = "America/New_York";
  try {
    return run();
  } finally {
    if (previous === undefined) delete process.env.TZ;
    else process.env.TZ = previous;
  }
}

afterEach(() => {
  Intl.PluralRules.prototype.select = originals.select;
  String.prototype.localeCompare = originals.localeCompare;
  Date.prototype.toLocaleString = originals.toLocaleString;
  Date.prototype.toLocaleDateString = originals.toLocaleDateString;
  Date.prototype.toLocaleTimeString = originals.toLocaleTimeString;
  Intl.DateTimeFormat = OriginalDateTimeFormat;
  Object.defineProperty(Intl.Collator.prototype, "compare", originalCollatorCompare);
  vi.restoreAllMocks();
});

describe("plural select cache", () => {
  it("caches a category per rules instance and number", async () => {
    const underlying = spyOnSelect();
    await loadPolyfills("ios");
    const rules = new Intl.PluralRules("en");

    expect(rules.select(1)).toBe("one");
    expect(rules.select(1)).toBe("one");
    expect(underlying).toHaveBeenCalledTimes(1);

    expect(rules.select(2)).toBe("other");
    expect(underlying).toHaveBeenCalledTimes(2);
  });

  it("misses the cache for rules with different resolved options", async () => {
    const underlying = spyOnSelect();
    await loadPolyfills("ios");
    const rules = new Intl.PluralRules("en");
    const fractional = new Intl.PluralRules("en", { minimumFractionDigits: 2 });

    rules.select(1);
    expect(underlying).toHaveBeenCalledTimes(1);

    fractional.select(1);
    expect(underlying).toHaveBeenCalledTimes(2);
  });

  it("bypasses the cache for a non-number value", async () => {
    const underlying = spyOnSelect();
    await loadPolyfills("ios");
    const rules = new Intl.PluralRules("en");

    expect(rules.select("1" as never)).toBe("one");
    expect(rules.select("1" as never)).toBe("one");
    expect(underlying).toHaveBeenCalledTimes(2);

    // The bypass never filled the cache for the number 1.
    expect(rules.select(1)).toBe("one");
    expect(underlying).toHaveBeenCalledTimes(3);
  });

  it("replaces a rules cache once it holds more than 1000 entries", async () => {
    const underlying = spyOnSelect();
    await loadPolyfills("ios");
    const rules = new Intl.PluralRules("en");

    for (let value = 0; value <= 1000; value++) rules.select(value);
    expect(underlying).toHaveBeenCalledTimes(1001);

    // The old entry misses because the map was replaced, but the answer is still right.
    expect(rules.select(0)).toBe("other");
    expect(underlying).toHaveBeenCalledTimes(1002);

    // The fresh map caches it again.
    rules.select(0);
    expect(underlying).toHaveBeenCalledTimes(1002);
  });

  it("returns the category the underlying rule returns", async () => {
    await loadPolyfills("ios");
    const rules = new Intl.PluralRules("en");
    const native = new Intl.PluralRules("en");

    expect(rules.select(1)).toBe(originals.select.call(native, 1));
    expect(rules.select(2)).toBe(originals.select.call(native, 2));
  });
});

describe("non-Android", () => {
  it("leaves localeCompare and the Date locale methods untouched", async () => {
    await loadPolyfills("ios");

    expect(String.prototype.localeCompare).toBe(originals.localeCompare);
    expect(Date.prototype.toLocaleString).toBe(originals.toLocaleString);
    expect(Date.prototype.toLocaleDateString).toBe(originals.toLocaleDateString);
    expect(Date.prototype.toLocaleTimeString).toBe(originals.toLocaleTimeString);
  });
});

describe("Android localeCompare", () => {
  it("shares one collator for a bare call and defers when given locales or options", async () => {
    const native = vi.fn(originals.localeCompare);
    String.prototype.localeCompare = native as unknown as typeof originals.localeCompare;
    const collatorCompare = originalCollatorCompare.get!;
    const collators = new Set<Intl.Collator>();
    Object.defineProperty(Intl.Collator.prototype, "compare", {
      configurable: true,
      get(this: Intl.Collator) {
        const bound = collatorCompare.call(this);
        const collator = this;
        return (a: string, b: string) => {
          collators.add(collator);
          return bound(a, b);
        };
      },
    });

    await loadPolyfills("android");

    expect("a".localeCompare("b")).toBe(-1);
    expect("a".localeCompare("b")).toBe(-1);
    expect(collators.size).toBe(1);
    expect(native).not.toHaveBeenCalled();

    "a".localeCompare("b", "en");
    "a".localeCompare("b", undefined, { sensitivity: "base" });
    expect(native).toHaveBeenCalledTimes(2);
  });
});

describe("Android Date locale methods", () => {
  it("adds the defaults each method lacked and keeps the wall time in UTC", async () => {
    await withoutTimeZone(async () => {
      const created = recordDateTimeFormat();
      await loadPolyfills("android");
      const date = new Date(2024, 0, 2, 3, 4, 5);
      expect(date.getTimezoneOffset()).toBe(300);

      expect(date.toLocaleDateString("en-US")).toBe(
        originals.toLocaleDateString.call(date, "en-US"),
      );
      expect(created[0]!.resolvedOptions()).toMatchObject({
        timeZone: "UTC",
        year: "numeric",
        month: "numeric",
        day: "numeric",
      });
      expect(created[0]!.resolvedOptions().hour).toBeUndefined();

      expect(date.toLocaleTimeString("en-US")).toBe(
        originals.toLocaleTimeString.call(date, "en-US"),
      );
      const time = created[1]!.resolvedOptions();
      expect(time.timeZone).toBe("UTC");
      expect(time.hour).toBeDefined();
      expect(time.minute).toBeDefined();
      expect(time.second).toBeDefined();
      expect(time.year).toBeUndefined();

      expect(date.toLocaleString("en-US")).toBe(originals.toLocaleString.call(date, "en-US"));
      expect(created[2]!.resolvedOptions()).toMatchObject({
        timeZone: "UTC",
        year: "numeric",
        hour: "numeric",
      });
    });
  });

  it("keeps an explicit date or time style and an explicit time zone", async () => {
    await withoutTimeZone(async () => {
      const created = recordDateTimeFormat();
      await loadPolyfills("android");
      const date = new Date(2024, 0, 2, 3, 4, 5);

      expect(date.toLocaleDateString("en-US", { dateStyle: "long" })).toBe(
        originals.toLocaleDateString.call(date, "en-US", { dateStyle: "long" }),
      );
      expect(created[0]!.resolvedOptions().dateStyle).toBe("long");
      expect(created[0]!.resolvedOptions().year).toBeUndefined();

      expect(date.toLocaleTimeString("en-US", { timeStyle: "short" })).toBe(
        originals.toLocaleTimeString.call(date, "en-US", { timeStyle: "short" }),
      );
      expect(created[1]!.resolvedOptions().timeStyle).toBe("short");
      expect(created[1]!.resolvedOptions().hour).toBeUndefined();

      expect(date.toLocaleString("en-US", { timeZone: "America/New_York" })).toBe(
        originals.toLocaleString.call(date, "en-US", { timeZone: "America/New_York" }),
      );
      expect(created[2]!.resolvedOptions().timeZone).toBe("America/New_York");
    });
  });

  it("falls through to the native method for what it cannot cache", async () => {
    // The native date-only method rejects a time style, so these mocks only record the call.
    const nativeDate = vi.fn(() => "native-date");
    const nativeTime = vi.fn(() => "native-time");
    Date.prototype.toLocaleDateString =
      nativeDate as unknown as typeof originals.toLocaleDateString;
    Date.prototype.toLocaleTimeString =
      nativeTime as unknown as typeof originals.toLocaleTimeString;
    const created = recordDateTimeFormat();
    await loadPolyfills("android");
    const date = new Date(2024, 0, 2);

    nativeDate.mockClear();
    date.toLocaleDateString("en-US", { timeStyle: "short" });
    new Date(Number.NaN).toLocaleDateString("en-US");
    date.toLocaleDateString("en-US", Object.create({ year: "numeric" }));
    expect(nativeDate).toHaveBeenCalledTimes(3);

    nativeTime.mockClear();
    date.toLocaleTimeString("en-US", { dateStyle: "short" });
    expect(nativeTime).toHaveBeenCalledTimes(1);

    expect(created).toHaveLength(0);
  });

  it("reuses one cached formatter for the same locale and options", async () => {
    const created = recordDateTimeFormat();
    await loadPolyfills("android");
    const date = new Date(2024, 0, 2);

    date.toLocaleDateString("en-US", { year: "numeric" });
    date.toLocaleDateString("en-US", { year: "numeric" });
    expect(created).toHaveLength(1);
  });
});
