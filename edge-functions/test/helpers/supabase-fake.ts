import { vi } from 'vitest';

/**
 * A small stateful stand-in for supabase-js: tables are arrays that filters,
 * updates and deletes really act on, so tests can assert what is left afterwards
 * rather than which calls were made. SQL functions are supplied per test; their own
 * behaviour is covered by backend/tests.
 */

export type Row = Record<string, unknown>;
type ErrorLike = { message: string; code?: string; status?: number };

export interface FakeUser {
  id: string;
  email?: string;
  last_sign_in_at?: string;
}

export interface FakeOptions {
  tables?: Record<string, Row[]>;
  /** Object paths in the loci-audio bucket. */
  objects?: string[];
  /** Access tokens GoTrue accepts. */
  tokens?: Record<string, FakeUser>;
  rpc?: Record<string, (args: Row) => unknown>;
}

export function createSupabaseFake(options: FakeOptions = {}) {
  const tables = options.tables ?? {};
  const objects = new Set(options.objects ?? []);
  const tokens = options.tokens ?? {};
  const rpcCalls: Array<{ name: string; args: Row }> = [];
  /** Queued failures by key, e.g. `users.select`, `deleteUser`, `storage.remove`. */
  const failures = new Map<string, ErrorLike[]>();

  const fail = (key: string, error: ErrorLike, times = 1) =>
    failures.set(key, [...(failures.get(key) ?? []), ...Array<ErrorLike>(times).fill(error)]);
  const nextFailure = (key: string) => failures.get(key)?.shift() ?? null;

  function builder(table: string) {
    const filters: Array<(row: Row) => boolean> = [];
    let op: 'select' | 'update' | 'delete' | 'upsert' = 'select';
    let values: Row = {};
    let conflictColumn = '';
    let headOnly = false;

    const run = () => {
      const error = nextFailure(`${table}.${op}`);
      if (error) return { data: null, count: null, error };
      if (op === 'upsert') {
        const rows = (tables[table] ??= []);
        const existing = rows.find((row) => row[conflictColumn] === values[conflictColumn]);
        if (existing) Object.assign(existing, values);
        else rows.push({ ...values });
        return { data: null, count: null, error: null };
      }
      const matches = (row: Row) => filters.every((filter) => filter(row));
      const rows = (tables[table] ?? []).filter(matches);
      if (op === 'update') rows.forEach((row) => Object.assign(row, values));
      if (op === 'delete') tables[table] = (tables[table] ?? []).filter((row) => !matches(row));
      return { data: headOnly ? null : rows, count: rows.length, error: null };
    };

    const chain = {
      select(_columns: string, opts?: { head?: boolean }) {
        headOnly = opts?.head ?? false;
        return chain;
      },
      update(next: Row) {
        op = 'update';
        values = next;
        return chain;
      },
      delete() {
        op = 'delete';
        return chain;
      },
      upsert(next: Row, opts: { onConflict: string }) {
        op = 'upsert';
        values = next;
        conflictColumn = opts.onConflict;
        return chain;
      },
      eq(column: string, value: unknown) {
        filters.push((row) => row[column] === value);
        return chain;
      },
      in(column: string, list: unknown[]) {
        filters.push((row) => list.includes(row[column]));
        return chain;
      },
      async maybeSingle() {
        const { data, error } = run();
        return { data: data?.[0] ?? null, error };
      },
      then<T>(resolve: (value: ReturnType<typeof run>) => T) {
        return Promise.resolve(run()).then(resolve);
      },
    };
    return chain;
  }

  const client = {
    from: builder,
    async rpc(name: string, args: Row = {}) {
      rpcCalls.push({ name, args });
      const error = nextFailure(`rpc.${name}`);
      if (error) return { data: null, error };
      const handler = options.rpc?.[name];
      if (!handler) return { data: null, error: { message: `no function ${name}` } };
      return { data: handler(args), error: null };
    },
    storage: {
      from: () => ({
        /** As storage-api lists: one level, with a folder as an entry whose id is null. */
        async list(prefix: string, { limit, offset = 0 }: { limit: number; offset?: number }) {
          const error = nextFailure('storage.list');
          if (error) return { data: null, error };
          const entries = new Map<string, string | null>();
          for (const path of objects) {
            if (!path.startsWith(`${prefix}/`)) continue;
            const [name, ...rest] = path.slice(prefix.length + 1).split('/');
            entries.set(name, rest.length ? null : path);
          }
          const page = [...entries]
            .sort(([a], [b]) => (a < b ? -1 : 1))
            .map(([name, id]) => ({ name, id }));
          return { data: page.slice(offset, offset + limit), error: null };
        },
        async remove(paths: string[]) {
          const error = nextFailure('storage.remove');
          if (error) return { data: null, error };
          return {
            data: paths.filter((path) => objects.delete(path)).map((name) => ({ name })),
            error: null,
          };
        },
      }),
    },
    auth: {
      async getUser(token: string) {
        const error = nextFailure('getUser');
        if (error) return { data: { user: null }, error };
        const user = tokens[token];
        return user
          ? { data: { user }, error: null }
          : { data: { user: null }, error: { message: 'invalid JWT', status: 403 } };
      },
      admin: {
        /** Cascades the way the foreign keys do. */
        deleteUser: vi.fn(async (authId: string) => {
          const error = nextFailure('deleteUser');
          if (error) return { data: null, error };
          const profile = tables.users?.find((row) => row.auth_id === authId);
          for (const name of Object.keys(tables)) {
            tables[name] = tables[name].filter(
              (row) =>
                row.auth_id !== authId &&
                (!profile || (row.user_id !== profile.id && row.owner_id !== profile.id))
            );
          }
          return { data: {}, error: null };
        }),
      },
    },
  };

  return { client, tables, objects, rpcCalls, fail };
}

export type SupabaseFake = ReturnType<typeof createSupabaseFake>;

/** An unsigned JWT; GoTrue's verdict comes from the fake's `tokens`. */
export function fakeJwt(claims: Row): string {
  const part = (value: unknown) => Buffer.from(JSON.stringify(value)).toString('base64url');
  return `${part({ alg: 'HS256' })}.${part(claims)}.sig`;
}
