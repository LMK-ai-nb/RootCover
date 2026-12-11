#!/usr/bin/env node
import { readFileSync } from 'node:fs';

const operations = {
  inspect: ['model', 'query'],
  'audit-roots': ['model', 'report'],
  'verify-replay': ['model', 'report'],
  query: ['checkpoint', 'query'],
  'audit-checkpoint': ['checkpoint', 'report'],
  compare: ['before', 'after', 'query'],
};

function usage() {
  console.log('Usage: node bin/rootcover-review.mjs OPERATION FILES');
  for (const [operation, files] of Object.entries(operations)) {
    console.log(`  ${operation} ${files.map(file => file.toUpperCase() + '.json').join(' ')}`);
  }
  console.log('Use - for one stdin file. Exit 0 on success, 2 on invalid input, 3 on report mismatch.');
}

function readText(path) {
  const bytes = readFileSync(path === '-' ? 0 : path);
  try {
    return new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes);
  } catch {
    throw new Error('Every review input must contain valid UTF-8 text.');
  }
}

async function main([operation, ...paths]) {
  if (!operation || operation === '--help') {
    usage();
    return operation ? 0 : 2;
  }
  if (!Object.hasOwn(operations, operation)) throw new Error('Unknown review operation.');
  const fields = operations[operation];
  if (paths.length !== fields.length || paths.filter(path => path === '-').length > 1) {
    throw new Error(`Expected ${fields.join(', ')}. Only one file can come from stdin.`);
  }
  const envelope = { version: 1, operation: operation.replaceAll('-', '_') };
  for (const [index, field] of fields.entries()) envelope[field] = readText(paths[index]);
  const { run_review } = await import('../dist/engine.js');
  const report = JSON.parse(run_review(JSON.stringify(envelope)));
  console.log(JSON.stringify(report, null, 2));
  if (report.error) return 2;
  return report.status === 'mismatch' ? 3 : 0;
}

try {
  process.exitCode = await main(process.argv.slice(2));
} catch (error) {
  console.error(JSON.stringify({ error: { code: 'HOST_ERROR', message: error.message } }));
  process.exitCode = 2;
}
