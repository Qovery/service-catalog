import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const template = readFileSync(new URL('../spa.js.tftpl', import.meta.url), 'utf8');

const LINE_SEPARATOR = String.fromCharCode(0x2028);
const PARAGRAPH_SEPARATOR = String.fromCharCode(0x2029);

// Terraform's jsonencode also escapes <, >, & and the two JS line separators.
const ESCAPED_BY_JSONENCODE = new RegExp(`[<>&${LINE_SEPARATOR}${PARAGRAPH_SEPARATOR}]`, 'g');

function jsonencode(value) {
  return JSON.stringify(value).replace(
    ESCAPED_BY_JSONENCODE,
    (c) => '\\u' + c.charCodeAt(0).toString(16).padStart(4, '0'),
  );
}

function render(rootDocument) {
  const placeholders = template.match(/\$\{[^}]*\}|%\{/g);
  assert.deepEqual(placeholders, ['${root_document}'], 'the template interpolates root_document only');
  return template.replace('${root_document}', () => jsonencode(rootDocument));
}

function load(rootDocument) {
  return vm.runInNewContext(`${render(rootDocument)}\nhandler;`);
}

function route(handler, uri) {
  return handler({ request: { uri, method: 'GET', headers: {} } }).uri;
}

const rewritten = ['/', '/projects', '/organization/a/project/b', '/organization/a/', '/assetsfoo/page'];

const passedThrough = [
  '/assets/index-abc123.js',
  '/assets',
  '/assets/',
  '/.well-known/security.txt',
  '/.well-known/apple-app-site-association',
  '/favicon.ico',
  '/robots.txt',
  '/manifest.webmanifest',
  '/404.html',
  '/static/js/main.abc.js',
  '/docs/v1.2',
];

test('an app route loads the root document', () => {
  const handler = load('index.html');
  for (const uri of rewritten) {
    assert.equal(route(handler, uri), '/index.html', uri);
  }
});

test('a file, an asset or a .well-known path is left as it is', () => {
  const handler = load('index.html');
  for (const uri of passedThrough) {
    assert.equal(route(handler, uri), uri, uri);
  }
});

test('the root document is a JS string literal, whatever it holds', () => {
  const rootDocument = `app"'</script>${LINE_SEPARATOR}.html`;
  assert.doesNotThrow(() => new vm.Script(render(rootDocument)));
  assert.equal(route(load(rootDocument), '/projects'), `/${rootDocument}`);
});
