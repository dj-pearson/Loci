import { readdirSync, readFileSync } from 'node:fs';
import { join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

export const REPO = fileURLToPath(new URL('../../..', import.meta.url));

export interface SourceFile {
  path: string;
  text: string;
}

/** Every file under a repo directory with one of the extensions. */
export function sources(directory: string, ...extensions: string[]): SourceFile[] {
  return readdirSync(join(REPO, directory), { recursive: true, withFileTypes: true })
    .filter((entry) => entry.isFile() && extensions.some((ext) => entry.name.endsWith(ext)))
    .map((entry) => join(entry.parentPath, entry.name))
    .map((path) => ({ path: relative(REPO, path), text: readFileSync(path, 'utf8') }));
}

export const read = (path: string) => readFileSync(join(REPO, path), 'utf8');
