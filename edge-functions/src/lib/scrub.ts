/** Text scrubbing shared by the logger and the error reporter. */

export const REDACTED = '[redacted]';
const COORDINATE_PATTERN = /-?\d{1,3}\.\d{4,}/g;
const EMAIL_PATTERN = /[\w.+-]+@[\w-]+\.[\w.]+/g;

/** Strips coordinates and emails from free text such as an exception message. */
export function scrubText(text: string): string {
  return text.replace(EMAIL_PATTERN, REDACTED).replace(COORDINATE_PATTERN, REDACTED);
}
