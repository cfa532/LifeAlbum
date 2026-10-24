// Use listing metadata only: sorting must not download every original file.
export type FileDates = { taken_at?: string | null; captured_at?: string | null; original_date?: string | null; created_at?: string | null; modified_at?: string | null };
function firstDate(values: (string | null | undefined)[]): number {
  for (const value of values) {
    const time = value ? Date.parse(value) : NaN;
    if (Number.isFinite(time)) return time;
  }
  return 0;
}
export function originalDate(file: FileDates): number {
  return firstDate([file.taken_at, file.captured_at, file.original_date, file.created_at, file.modified_at]);
}
export function modifiedDate(file: FileDates): number {
  return firstDate([file.modified_at, file.created_at]);
}
