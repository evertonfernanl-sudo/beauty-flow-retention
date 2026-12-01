import assert from "node:assert/strict";
import { findAvailableAppointmentStart } from "./appointment-availability";

const time = (clock: string) => Date.parse(`2026-12-02T${clock}:00Z`);
const block = (start: string, end: string) => ({
  start_datetime: new Date(time(start)).toISOString(),
  end_datetime: new Date(time(end)).toISOString(),
});

assert.equal(
  findAvailableAppointmentStart(time("09:00"), time("18:00"), time("09:01"), 45, [
    block("10:00", "10:30"),
    block("09:00", "09:30"),
  ]),
  time("10:30"),
);

assert.equal(
  findAvailableAppointmentStart(time("09:00"), time("18:00"), time("09:01"), 30, [
    block("09:00", "09:30"),
    block("10:00", "10:30"),
  ]),
  time("09:30"),
);

assert.equal(
  findAvailableAppointmentStart(time("09:00"), time("18:00"), time("17:01"), 45, [
    block("17:00", "17:30"),
  ]),
  null,
);

assert.equal(
  findAvailableAppointmentStart(time("09:00"), time("18:00"), time("08:00"), 60, []),
  time("09:00"),
);
