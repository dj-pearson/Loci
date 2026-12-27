import { beforeAll, describe, expect, it } from 'vitest';
import { loadApp } from './helpers/app.js';
import { check, type Contract, type Schema } from './helpers/contract.js';
import { read, sources } from './helpers/files.js';
import { createSupabaseFake } from './helpers/supabase-fake.js';

/**
 * US-247: the apps and the sidecar may only name tables, columns, functions, buckets
 * and routes that exist. contract/schema.json is kept true to the migrations by
 * backend/tests/95_schema_snapshot_test.sh.
 */
let contract: Contract;

beforeAll(async () => {
  const { app } = await loadApp(createSupabaseFake());
  contract = {
    schema: JSON.parse(read('edge-functions/contract/schema.json')) as Schema,
    routes: app.routes.filter((r) => r.method !== 'ALL').map((r) => r.path.slice(1)),
  };
});

const problemsIn = (files: ReturnType<typeof sources>, client: boolean) => {
  expect(files.length).toBeGreaterThan(5);
  return files.flatMap((file) => check(file, contract, client));
};

describe('everyone keeps to the contract', () => {
  it('the sidecar', () => {
    expect(problemsIn(sources('edge-functions/src', '.ts'), false)).toEqual([]);
  });

  it('the iOS app', () => {
    expect(problemsIn(sources('Lociate', '.swift'), true)).toEqual([]);
  });

  it('the Android app', () => {
    expect(problemsIn(sources('android/app/src/main', '.kt'), true)).toEqual([]);
  });

  it('the contract document lists every edge route', () => {
    const document = read('docs/API_CONTRACT.md');
    expect(contract.routes.filter((route) => !document.includes(`/${route}`))).toEqual([]);
  });

  it('the contract document lists every function the sidecar may call', () => {
    const document = read('docs/API_CONTRACT.md');
    const names = Object.keys(contract.schema.functions).filter(
      (name) => !name.startsWith('current_user_') && name !== 'can_read_shared_audio'
    );
    expect(names.filter((name) => !document.includes(name))).toEqual([]);
  });
});

describe('the check notices', () => {
  const swift = (text: string) => check({ path: 'A.swift', text }, contract, true);

  it.each([
    ['.from("locus").select()', 'no table "locus"'],
    ['.from("loci")\n.select("id, audio_file_url")\n.execute()', 'no column "loci.audio_file_url"'],
    ['.from("users").select { filter { eq("tier", x) } }', 'no column "users.tier"'],
    ['.from("users").update(["push_token": x])', 'no column "users.push_token"'],
    ['.from("households").insert(row)', 'clients may not insert "households"'],
    ['.from("loci").delete().eq("id", value: id)', 'clients may not delete "loci"'],
    ['supabase.storage.from("audio")', 'no bucket "audio"'],
    ['const val AUDIO_BUCKET = "audio"', 'no bucket "audio"'],
    ['.rpc("delete_user_account")', 'no function "delete_user_account"'],
    ['.rpc("accept_household_invite")', 'clients may not call "accept_household_invite"'],
    ['.rpc("create_household", params: ["p_title": name])', 'no called function takes "p_title"'],
    ['enum CodingKeys: String, CodingKey {\n case a = "audio_file_url"\n}', 'no column named "audio_file_url"'],
    ['@SerialName("audio_file_url") val a: String', 'no column named "audio_file_url"'],
    ['functions.invoke("account/delete")', 'edge paths start with api/, not "account/delete"'],
    ['"$base/functions/v1/account/delete"', 'edge paths start with functions/v1/api/'],
    ['invoke("api/household/invite/regenerate")', 'no route "api/household/invite/regenerate"'],
    ['"api/houses/\\(id)"', 'no route "api/houses/"'],
  ])('%s', (source, problem) => {
    expect(swift(source)).toEqual([expect.stringContaining(problem)]);
  });

  it('accepts correct calls', () => {
    expect(
      swift(`
        // .from("retired_table")
        supabase.from("loci").upsert(row).select("*").execute()
        supabase.from("household_members").delete().eq("user_id", value: id).execute()
        _state.update { it.copy(done = true) }
        supabase.rpc("create_household", params: ["p_name": name])
        supabase.functions.invoke("api/account/delete")
        let path = "api/household/invite/\\(action)"
        supabase.storage.from("loci-audio")
      `)
    ).toEqual([]);
  });
});
