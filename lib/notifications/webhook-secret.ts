import { timingSafeEqual } from 'node:crypto';

/** Constant-time secret comparison — avoids leaking the secret byte by byte. */
export function secretMatches(provided: string | null, expected: string | undefined): boolean {
  if (!provided || !expected) return false;
  const a = Buffer.from(provided);
  const b = Buffer.from(expected);
  if (a.length !== b.length) return false;
  return timingSafeEqual(a, b);
}
