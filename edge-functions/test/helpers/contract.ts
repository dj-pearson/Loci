import type { SourceFile } from './files.js';

/**
 * Finds what a source file asks of the backend and compares it with the schema
 * snapshot and the sidecar's routes. It reads the call shapes supabase-swift,
 * supabase-kt and supabase-js share: from("table"), eq("column", ...), rpc("name").
 */

type Verb = 'select' | 'insert' | 'update' | 'delete';

export interface Schema {
  tables: Record<string, { columns: string[]; client: Record<Verb, boolean> }>;
  functions: Record<string, { args: string[]; client: boolean }>;
  buckets: string[];
}

export interface Contract {
  schema: Schema;
  /** Paths such as `api/account/delete`. */
  routes: string[];
}

const FILTERS =
  /\b(?:eq|neq|gt|gte|lt|lte|in|isIn|is|exact|order|contains|set)\(\s*(?:column\s*=\s*)?"([a-z_]+)"/g;

const lineOf = (text: string, index: number) => text.slice(0, index).split('\n').length;

/** The rest of the query that starts at `start`. */
function chainAfter(text: string, start: number): string {
  const rest = text.slice(start, start + 3000);
  const end = rest.search(/\.execute\(\)|\.from\(|\n\s*\n|;/);
  return end < 0 ? rest : rest.slice(0, end);
}

function selectedColumns(chain: string): string[] {
  const lists = [
    ...[...chain.matchAll(/\bselect\(\s*"([^"]*)"/g)].map((match) => match[1]),
    ...[...chain.matchAll(/\bColumns\.raw\(\s*"([^"]*)"/g)].map((match) => match[1]),
    ...[...chain.matchAll(/\bColumns\.list\(([^)]*)\)/g)].map((match) => match[1].replaceAll('"', '')),
  ];
  return lists
    .flatMap((list) => list.split(','))
    .map((column) => column.trim())
    .filter((column) => /^[a-z_]+$/.test(column));
}

/** Problems in one file. `client` also applies what signed-in users may do. */
export function check(file: SourceFile, contract: Contract, client: boolean): string[] {
  const { schema, routes } = contract;
  // Comments may name retired things. Quotes differ by language.
  const text = file.text
    .replace(/^\s*(?:\/\/|\*|\/\*).*$/gm, '')
    .replaceAll("'", '"');
  const problems: string[] = [];
  const report = (index: number, problem: string) =>
    problems.push(`${file.path}:${lineOf(text, index)} ${problem}`);

  for (const match of text.matchAll(/\.from\(\s*"([^"]+)"\s*\)/g)) {
    const name = match[1];
    if (/storage\s*$/.test(text.slice(0, match.index))) {
      if (!schema.buckets.includes(name)) report(match.index, `no bucket "${name}"`);
      continue;
    }
    const table = schema.tables[name];
    if (!table) {
      report(match.index, `no table "${name}"`);
      continue;
    }
    const chain = chainAfter(text, match.index + match[0].length);
    const columns = [
      ...selectedColumns(chain),
      ...[...chain.matchAll(FILTERS)].map((filter) => filter[1]),
      ...[...chain.matchAll(/\bupdate\(\s*\[\s*"([a-z_]+)"\s*:/g)].map((update) => update[1]),
    ];
    for (const column of new Set(columns)) {
      if (!table.columns.includes(column)) report(match.index, `no column "${name}.${column}"`);
    }
    if (client) {
      // The verb comes right after from(); a later `.update` belongs to something else.
      const called = /^\s*\.(insert|upsert|update|delete)\b/.exec(chain)?.[1];
      const verb = (called === 'upsert' ? 'insert' : called) as Verb | undefined;
      if (verb && !table.client[verb]) report(match.index, `clients may not ${verb} "${name}"`);
    }
  }

  for (const match of text.matchAll(/\b\w*BUCKET\w*\s*=\s*"([^"]+)"/gi)) {
    if (!schema.buckets.includes(match[1])) report(match.index, `no bucket "${match[1]}"`);
  }

  const calledArgs = new Set<string>();
  for (const match of text.matchAll(/\.rpc\(\s*(?:function\s*=\s*)?"([^"]+)"/g)) {
    const fn = schema.functions[match[1]];
    if (!fn) report(match.index, `no function "${match[1]}"`);
    else if (client && !fn.client) report(match.index, `clients may not call "${match[1]}"`);
    fn?.args.forEach((arg) => calledArgs.add(arg));
  }
  for (const match of text.matchAll(/"?\b(p_[a-z_]+)"?\s*(?::|=|,|\bto\b)/g)) {
    if (!calledArgs.has(match[1])) report(match.index, `no called function takes "${match[1]}"`);
  }

  // Wire names: Swift CodingKeys and Kotlin @SerialName. Only snake_case ones are
  // columns; the sidecar's own JSON is camelCase.
  const known = new Set([
    ...Object.values(schema.tables).flatMap((table) => table.columns),
    ...Object.values(schema.functions).flatMap((fn) => fn.args),
  ]);
  const wireNames = [
    ...[...text.matchAll(/\bCodingKeys\b[^{]*\{([^}]*)\}/g)].flatMap((block) =>
      [...block[1].matchAll(/"([^"]+)"/g)].map((name) => ({ name: name[1], index: block.index }))
    ),
    ...[...text.matchAll(/@SerialName\("([^"]+)"\)/g)].map((m) => ({ name: m[1], index: m.index })),
  ];
  for (const { name, index } of wireNames) {
    if (name.includes('_') && !known.has(name)) report(index, `no column named "${name}"`);
  }

  if (client) {
    for (const match of text.matchAll(/functions\/v1\/(?!api\/)[a-z]/g)) {
      report(match.index, 'edge paths start with functions/v1/api/');
    }
    for (const match of text.matchAll(/\bfunctions\s*\.\s*invoke\(\s*(?:function\s*=\s*)?"(?!\/?api\/)([^"]*)"/g)) {
      report(match.index, `edge paths start with api/, not "${match[1]}"`);
    }
    // A path cut off by interpolation has to be the start of some route.
    for (const match of text.matchAll(/(?:functions\/v1\/|"\/?)(api\/[\w/-]*)([\\$]?)/g)) {
      const [, path, interpolated] = match;
      const found = interpolated
        ? routes.some((route) => route.startsWith(path))
        : routes.includes(path.replace(/\/$/, ''));
      if (!found) report(match.index, `no route "${path}"`);
    }
  }

  return problems;
}
