// The time where the person is, which may not be this computer's: they travel and the Mac stays home.
// CONTRACT.md section: Time zones.
//
// A phone sends its zone's name ("America/New_York") with what it sends, and nothing else about
// where it is. A name that's missing, or that isn't one, means this computer's own zone.

const DAY = 24 * 60 * 60_000;

export class Zone {
  /** "America/New_York". */
  readonly name: string;
  /** The name it was made with, or nothing for this computer's own. */
  readonly given?: string;
  /** Where the phone was as the words went out, when they were written here and waited for a flight. Else this one. */
  readonly now: Zone;
  private readonly clock: Intl.DateTimeFormat;

  /** This computer's zone without a name. Throws for a name that isn't one. */
  constructor(name?: string, now?: Zone) {
    this.given = name;
    this.now = now ?? this;
    this.clock = new Intl.DateTimeFormat("en-US", {
      timeZone: name, hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric",
    });
    this.name = this.clock.resolvedOptions().timeZone;
  }

  /** What a clock there reads at a moment, held in a Date whose UTC fields are the ones to read. */
  wall(at: Date): Date {
    const read: Record<string, number> = {};
    for (const { type, value } of this.clock.formatToParts(at)) read[type] = Number(value);
    return new Date(Date.UTC(read.year, read.month - 1, read.day, read.hour, read.minute, read.second));
  }

  /** How far a clock there is ahead of UTC, in milliseconds. */
  private ahead(at: Date): number {
    return this.wall(at).getTime() - Math.floor(at.getTime() / 1000) * 1000;
  }

  /**
   * The moment a clock there reads `wall`, written as `wall()` writes it. A time that comes twice, as
   * the clocks go back, is the first of the two. One that never comes, as they go forward, is as much
   * later as they moved: 2:30 is 3:30. JavaScript reads this computer's own time the same way.
   * With `now`, a time that comes twice is the second once the first has passed: at 1:30 the second
   * time round, "in 20 minutes" is a 1:50 still to come.
   */
  moment(wall: Date, now?: Date): Date {
    const before = this.ahead(new Date(wall.getTime() - DAY)), after = this.ahead(new Date(wall.getTime() + DAY));
    const [first, second] = [before, after].map((ahead) => new Date(wall.getTime() - ahead));
    const firstReads = this.ahead(first) === before, secondReads = this.ahead(second) === after;
    if (firstReads && secondReads) return now && first <= now && second > first ? second : first;
    return secondReads ? second : first;
  }

  /** The moment it's this hour there, `days` from the day it is there at `from`. */
  on(from: Date, days: number, hour: number, minute = 0): Date {
    const today = this.wall(from);
    return this.moment(new Date(Date.UTC(today.getUTCFullYear(), today.getUTCMonth(), today.getUTCDate() + days, hour, minute)));
  }

  /**
   * "2026-11-12T09:00:00-07:00": a moment as a clock there reads it, to the minute. The seconds are
   * always there because the app's ISO 8601 reader needs them next to an offset.
   */
  iso(at: Date): string {
    const wall = this.wall(at), offset = Math.round(this.ahead(at) / 60_000);
    return `${pad(wall.getUTCFullYear(), 4)}-${pad(wall.getUTCMonth() + 1)}-${pad(wall.getUTCDate())}T${pad(wall.getUTCHours())}:${pad(wall.getUTCMinutes())}:00` +
      `${offset < 0 ? "-" : "+"}${pad(Math.floor(Math.abs(offset) / 60))}:${pad(Math.abs(offset) % 60)}`;
  }

  /** A moment there in words, with the parts asked for. */
  words(at: Date, parts: Intl.DateTimeFormatOptions): string {
    return at.toLocaleString("en-US", { ...parts, timeZone: this.given });
  }
}

/** The zone a phone named, or this computer's when it named none, or one nobody knows. `now`: the one it's in by now, when it named another. */
export function zoneFrom(name: unknown, now?: unknown): Zone {
  const moved = now === undefined ? undefined : zoneFrom(now);
  const later = moved?.given ? moved : undefined;
  // Names only: "+05:30" would be taken too, and says nothing about daylight saving.
  if (typeof name === "string" && /^[A-Za-z][\w+/-]{0,63}$/.test(name)) {
    try { return new Zone(name, later); } catch { /* not one this computer knows */ }
  }
  return new Zone(undefined, later);
}

function pad(n: number, to = 2) { return String(n).padStart(to, "0"); }
