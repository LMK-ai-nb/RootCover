import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { run_request, run_review, run_session } from '../dist/engine.js';

function fixture(name) {
  return readFileSync(new URL(`../examples/${name}.json`, import.meta.url), 'utf8');
}

function review(operation, fields) {
  return JSON.parse(run_review(JSON.stringify({ version: 1, operation, ...fields })));
}

function feasibilityModel(range) {
  return JSON.stringify({
    version: 1,
    mode: 'feasibility',
    variables: ['x'],
    box: [[0, 1]],
    constraints: [{ expression: 'x', range }],
    contractors: { propagation: false, newton: false },
    options: { max_assessments: 512, tolerance: 1 / 64 },
  });
}

function checkpoint(source) {
  const result = JSON.parse(run_session(source, 512, 'start'));
  assert.equal(result.error, undefined);
  return { ...result, checkpointText: JSON.stringify(result.checkpoint) };
}

test('RootCover reviews the nonsquare model and detects a supplied box outside it', () => {
  const raw = feasibilityModel([0, 0.25]);
  const checked = review('inspect', { model: raw, query: '{"version":1,"box":[[0,0.125]]}' });
  assert.equal(checked.kind, 'rootcover.model_inspection');
  assert.equal(checked.truth, 'true');
  const outside = review('inspect', { model: raw, query: '{"version":1,"box":[[-1,0]]}' });
  assert.equal(outside.error.code, 'INVALID_REVIEW');
});

test('a report can be checked as a root witness list or as a full replay', () => {
  const model = fixture('geometry');
  const result = JSON.parse(run_request(model));
  const report = JSON.stringify({ request_source: model, result });
  const witness = review('audit_roots', { model, report });
  assert.equal(witness.status, 'verified');
  assert.equal(witness.verified_root_count, 2);
  assert.equal(witness.coverage_verified, false);
  assert.equal(review('verify_replay', { model, report }).status, 'verified');

  result.stats.splits += 1;
  const changed = review('verify_replay', { model, report: JSON.stringify(result) });
  assert.equal(changed.status, 'mismatch');
  assert.equal(changed.difference, '/result/stats/splits');
  const duplicate = report.replace('"root_count":', '"root_count":2,"root_count":');
  assert.equal(review('audit_roots', { model, report: duplicate }).error.code, 'INVALID_REVIEW');
});

test('verified coverage distinguishes feasibility, exclusion and unexamined points', () => {
  const raw = feasibilityModel([0, 0.25]);
  const initial = JSON.parse(run_session(raw, 1, 'start'));
  const done = checkpoint(raw);
  const query = JSON.stringify({ version: 1, project: ['x'], points: [[0.125], [0.875], [1.125]] });
  const report = review('query', { checkpoint: done.checkpointText, query });
  assert.equal(report.mode, 'checkpoint_query');
  assert.deepEqual(report.points.map(point => point.status), ['feasible', 'excluded', 'out_of_scope']);
  assert.equal(report.projections.length, 1);
  assert.equal(review('query', { checkpoint: JSON.stringify(initial.checkpoint), query }).points[1].status, 'unknown');

  const saved = JSON.stringify({ request_source: raw, result: done.result });
  assert.equal(review('audit_checkpoint', { checkpoint: done.checkpointText, report: saved }).status, 'verified');
});

test('comparing revised observation bands records new and lost certified regions', () => {
  const before = checkpoint(feasibilityModel([0, 0.25]));
  const after = checkpoint(feasibilityModel([0.75, 1]));
  const fields = {
    before: before.checkpointText,
    after: after.checkpointText,
    query: '{"version":1,"max_assessments":512}',
  };
  const checked = review('compare', fields);
  assert.equal(checked.kind, 'rootcover.checkpoint_comparison');
  assert.equal(checked.scope, 'verified_inner_cells_in_common_domain');
  assert(checked.before_counts.removed > 0);
  assert(checked.after_counts.added > 0);
  const clipped = review('compare', { ...fields, query: '{"version":1,"focus":[[0,0.25]]}' });
  assert.equal(clipped.after_source_cells, 0);
  assert(clipped.before_counts.removed > 0);
});

test('review CLI accepts original files and has separate mismatch and error codes', () => {
  const folder = new URL('../work/', import.meta.url);
  mkdirSync(folder, { recursive: true });
  const tmp = mkdtempSync(new URL('../work/review-cli-', import.meta.url));
  const request = join(tmp, 'model.json');
  const report = join(tmp, 'report.json');
  const model = fixture('geometry');
  const expected = JSON.parse(run_request(model));
  writeFileSync(request, model, 'utf8');
  writeFileSync(report, JSON.stringify(expected), 'utf8');
  const cli = (...parts) => spawnSync(process.execPath, ['bin/rootcover-review.mjs', ...parts], { encoding: 'utf8' });
  let run = cli('verify-replay', request, report);
  assert.equal(run.status, 0, run.stdout + run.stderr);
  expected.root_count = 1;
  writeFileSync(report, JSON.stringify(expected), 'utf8');
  run = cli('verify-replay', request, report);
  assert.equal(run.status, 3, run.stdout + run.stderr);
  assert.equal(JSON.parse(run.stdout).difference, '/result/root_count');
  run = cli('audit-roots', request, report);
  assert.equal(run.status, 2, run.stdout + run.stderr);
  const unknown = JSON.parse(run_review('{"version":1,"operation":"inspect","extra":true}'));
  assert.equal(unknown.error.code, 'INVALID_REVIEW');
});
