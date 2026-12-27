const UUID =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/**
 * Maps a web path such as /open/<id> or /locus/<id>/ to the app's custom URL,
 * lociate://locus/<id>. Returns null for anything that is not a note id, so a
 * mistyped link never tries to launch the app.
 */
export function appUrlForPath(pathname: string): string | null {
  const parts = pathname.split('/').filter(Boolean);
  if (parts.length !== 2) return null;
  const [root, id] = parts;
  if (root !== 'open' && root !== 'locus') return null;
  return id && UUID.test(id) ? `lociate://locus/${id.toLowerCase()}` : null;
}

/** iPadOS reports itself as a Mac, so touch support is part of the test. */
export function isMobile(userAgent: string, maxTouchPoints: number): boolean {
  if (/iPhone|iPod|iPad|Android/i.test(userAgent)) return true;
  return /Macintosh/i.test(userAgent) && maxTouchPoints > 1;
}
