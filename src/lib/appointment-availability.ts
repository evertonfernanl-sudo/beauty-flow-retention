interface BusyInterval {
  start_datetime: string;
  end_datetime: string;
}

export function findAvailableAppointmentStart(
  windowStart: number,
  windowEnd: number,
  after: number,
  durationMinutes: number,
  intervals: BusyInterval[],
): number | null {
  const duration = durationMinutes * 60_000;
  if (!(duration > 0)) return null;
  const minute = (time: number) => Math.ceil(time / 60_000) * 60_000;
  let start = minute(Math.max(windowStart, after));

  const busy = intervals
    .map((interval) => ({ start: Date.parse(interval.start_datetime), end: Date.parse(interval.end_datetime) }))
    .filter((interval) => interval.start < interval.end)
    .sort((left, right) => left.start - right.start);

  for (const interval of busy) {
    if (start + duration <= interval.start) break;
    if (start < interval.end) start = minute(interval.end);
  }

  return start + duration <= windowEnd ? start : null;
}
