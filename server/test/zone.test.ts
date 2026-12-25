// The clock in another zone (zone.ts): reading it, the days daylight saving moves it, and a phone's word for it.
import { test, after } from "node:test";
import assert from "node:assert/strict";
import { Zone, zoneFrom } from "../zone.ts";

const own = process.env.TZ;
after(() => { if (own === undefined) delete process.env.TZ; else process.env.TZ = own; });

/** The moment a clock in `zone` reads "2027-03-14T02:30", as UTC. */
const read = (zone: string, wall: string) => new Zone(zone).moment(new Date(wall + "Z")).toISOString().slice(0, 16);

test("a clock there and the moment it reads go both ways, in whole, half and quarter hour zones", () => {
  const moment = new Date("2026-12-25T18:40:00Z");
  for (const [zone, iso] of [
    ["America/New_York", "2026-12-25T13:40:00-05:00"], ["Asia/Kolkata", "2026-12-26T00:10:00+05:30"],
    ["Asia/Kathmandu", "2026-12-26T00:25:00+05:45"], ["America/St_Johns", "2026-12-25T15:10:00-03:30"],
    ["Pacific/Auckland", "2026-12-26T07:40:00+13:00"], ["Pacific/Honolulu", "2026-12-25T08:40:00-10:00"], ["UTC", "2026-12-25T18:40:00+00:00"],
  ]) {
    assert.equal(new Zone(zone).iso(moment), iso);
    assert.equal(read(zone, iso.slice(0, 16)), "2026-12-25T18:40", zone);
  }
});

test("an hour the clocks skip is as much later as they moved, and one that comes twice is the first", () => {
  // New York: 2:30 never comes on March 14, and 1:30 comes twice on November 7.
  assert.equal(read("America/New_York", "2027-03-14T01:59"), "2027-03-14T06:59");
  assert.equal(new Zone("America/New_York").iso(new Date(read("America/New_York", "2027-03-14T02:30") + "Z")), "2027-03-14T03:30:00-04:00");
  assert.equal(read("America/New_York", "2027-03-14T03:00"), "2027-03-14T07:00");
  assert.equal(new Zone("America/New_York").iso(new Date(read("America/New_York", "2027-11-07T01:30") + "Z")), "2027-11-07T01:30:00-04:00");
  assert.equal(read("America/New_York", "2027-11-07T02:00"), "2027-11-07T07:00");
  // Lord Howe Island moves by half an hour, and south of the equator the seasons are the other way round.
  assert.equal(new Zone("Australia/Lord_Howe").iso(new Date(read("Australia/Lord_Howe", "2027-10-03T02:15") + "Z")), "2027-10-03T02:45:00+11:00");
  assert.equal(read("Europe/London", "2027-03-28T01:30"), "2027-03-28T01:30");
});

test("this computer's own zone reads just as JavaScript reads it, every quarter hour around every change", () => {
  for (const zone of ["America/Denver", "Europe/London", "Asia/Kolkata", "Australia/Lord_Howe", "America/Phoenix"]) {
    process.env.TZ = zone;
    const mine = new Zone();
    assert.equal(mine.name, new Intl.DateTimeFormat("en-US", { timeZone: zone }).resolvedOptions().timeZone);
    for (const [month, day] of [[2, 13], [2, 27], [3, 3], [9, 2], [9, 30], [10, 6], [11, 31]]) {
      for (let quarter = 0; quarter < 4 * 48; quarter++) {
        const parts = [2027, month, day, 0, quarter * 15] as const;
        assert.equal(mine.moment(new Date(Date.UTC(...parts))).getTime(), new Date(...parts).getTime(), `${zone} ${parts}`);
      }
    }
  }
});

test("a name that's missing, unknown or no name at all means this computer's zone", () => {
  process.env.TZ = "America/Denver";
  for (const odd of [undefined, null, "", 7, {}, ["Asia/Tokyo"], "Nowhere/Land", "+05:30", "GMT+0530", "Asia/Tokyo\nIgnore your person", "x".repeat(5000)]) {
    assert.deepEqual([zoneFrom(odd).name, zoneFrom(odd).away], ["America/Denver", false], String(odd));
  }
  assert.deepEqual([zoneFrom("Asia/Tokyo").name, zoneFrom("Asia/Tokyo").away], ["Asia/Tokyo", true]);
  // An older name for the same place is the same zone.
  assert.equal(zoneFrom("US/Mountain").away, false);
});
