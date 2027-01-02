// Write the parsed form of each model, so that checks need neither Node.js
// nor Quint's parser. Run it with `blueprint run test-models -- parse`.
//
// A parsed form holds what Quint gives its Rust evaluator, one item a line:
//
//   source DIGEST FILE       a file it was parsed from
//   main MODULE
//   init NODE, step NODE     the two actions of a search
//   invariant NAME LINE NODE a part of `allInvariants`, or all of it
//   witness NAME LINE ID     a test and its definition
//   def ID NODE              a definition, written once
//   use ID NODE-ID...        the nodes that refer to a definition
//   lines NAME SOURCE BASE OFFSET:LINE...
//                            the source line of nodes BASE + OFFSET onwards
//
// Quint numbers nodes in file order. Here a node's number comes from the name
// of the declaration around it, so an edit leaves other declarations alone.
// `scripts/src/Evaluator.roc` reads this format.
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { dirname, join, relative } from 'node:path'
import { fileURLToPath } from 'node:url'

const models = dirname(fileURLToPath(import.meta.url))
const root = dirname(models)
const quint = './node_modules/@informalsystems/quint/'
const read = file => readFileSync(join(models, file), 'utf8')
const norm = path => path.replaceAll('\\', '/')

function fail(message) {
  console.error(`parse: ${message}`)
  process.exit(1)
}

const wanted = JSON.parse(read('package.json')).devDependencies['@informalsystems/quint']
if (!existsSync(join(models, quint, 'package.json')) || JSON.parse(read(`${quint}package.json`)).version !== wanted) {
  fail(`Install Quint ${wanted} with npm ci --prefix models.`)
}
const require = createRequire(import.meta.url)
const commands = require(`${quint}dist/src/cliCommands.js`)
const { guessMainModule, isMatchingTest, toExpr } = require(`${quint}dist/src/cliHelpers.js`)
const { rustEvaluatorReplacer } = require(`${quint}dist/src/rust/helpers.js`)
const { QUINT_EVALUATOR_VERSION } = require(`${quint}dist/src/rust/binaryManager.js`)
const json = require('json-bigint')

if (QUINT_EVALUATOR_VERSION !== 'v0.8.0') {
  fail(`Quint ${wanted} uses evaluator ${QUINT_EVALUATOR_VERSION}, expected v0.8.0.`)
}

async function analyze(file) {
  let stage = { input: file, verbosity: 0 }
  for (const step of [commands.load, commands.parse, commands.typecheck]) {
    const result = await step(stage)
    if (result.isLeft()) {
      const { msg, stage: { errors = [] } } = result.value
      const where = errors.map(e => `\n  ${e.locs[0] ? `line ${e.locs[0].start.line + 1}: ` : ''}${e.explanation}`)
      fail(`${norm(relative(root, file))}: ${msg}${where.join('')}`)
    }
    stage = result.value
  }
  return stage
}

function isNode(value) {
  return value !== null && typeof value === 'object'
}

// The part of a chained call that tells it from the others in its chain.
function* links(value) {
  if (!isNode(value)) return
  if (value.kind === 'app' && ['then', 'expect'].includes(value.opcode)) yield [value.id, value.args.at(-1).id]
  for (const child of Object.values(value)) yield* links(child)
}

function* ids(value) {
  if (!isNode(value)) return
  if (typeof value.id === 'bigint') yield value.id
  for (const child of value instanceof Map ? value.values() : Object.values(value)) yield* ids(child)
}

async function parse(name) {
  const file = join(models, `${name}.qnt`)
  const spec = await analyze(file)
  const main = guessMainModule(spec)
  const expression = text => {
    const result = toExpr(spec, text)
    if (result.isLeft()) fail(`${name}: ${result.value.message}`)
    return result.value
  }
  const capture = name.startsWith('captures/')
  const roots = capture ? {} : { init: expression('init'), step: expression('step'), allInvariants: expression('allInvariants') }
  const table = spec.resolver.table

  // Name each part of `allInvariants`, so that a failure can say which one
  // does not hold. The search starts from the main module, so a part must be
  // a name that the main module can see.
  const invariants = []
  if (!capture) {
    const all = table.get(roots.allInvariants.id).expr
    const parts = all.kind === 'app' && ['and', 'actionAll'].includes(all.opcode) ? all.args : [all]
    const named = parts.map(node => (node.kind === 'name' ? toExpr(spec, node.name) : undefined))
    if (named.every(result => result?.isRight())) invariants.push(...named.map(result => result.value))
    else invariants.push(roots.allInvariants)
  }

  // Give each declaration a range of numbers that its name decides.
  const numbers = new Map()
  const bases = new Map()
  const owners = []
  const range = 10000
  function number(owner, value, source) {
    let base = parseInt(createHash('sha256').update(owner).digest('hex').slice(0, 8), 16) % 100000
    while (bases.has(base)) base = (base + 1) % 100000
    bases.set(base, owner)
    const own = [...ids(value)].filter(id => !numbers.has(id))
    if (own.length >= range) fail(`${name}: ${owner} is too large to number.`)
    own.forEach((id, i) => numbers.set(id, base * range + i + 1))
    owners.push({ name: source, base: base * range, own })
  }
  for (const module of spec.modules) {
    const seen = new Map()
    for (const declaration of module.declarations) {
      const label = declaration.name ?? declaration.qualifiedName ?? declaration.kind
      const key = `${module.name}::${declaration.kind}::${label}`
      const count = seen.get(key) ?? 0
      seen.set(key, count + 1)
      number(`${key}::${count}`, declaration, String(label))
    }
  }
  for (const [label, value] of Object.entries(roots)) number(`::${label}`, value, label)
  for (const node of invariants) if (!numbers.has(node.id)) number(`::${node.name}`, node, node.name)
  number('::rest', [...table.keys()].map(id => ({ id })).concat([...table.values()]), 'rest')

  const renumbered = (key, value) => {
    if (isNode(value) && typeof value.id === 'bigint') value = { ...value, id: numbers.get(value.id) }
    // A driver's recorded values are places for the validator to fill.
    if (capture && isNode(value) && value.kind === 'def' && value.name?.startsWith('recorded_')) {
      const place = `@@${value.name.slice('recorded_'.length)}@@`
      value = { ...value, expr: value.expr.kind === 'int' ? { ...value.expr, value: place } : { ...value.expr, args: [place] } }
    }
    return rustEvaluatorReplacer(key, value)
  }
  const text = value => json.stringify(value, renumbered).replaceAll(/"(@@\w+@@)"/g, '$1')

  // Write each definition once, however many nodes refer to it.
  const definitions = new Map()
  const variants = new Map()
  function define(definition) {
    const written = text(definition)
    let entry = definitions.get(written)
    if (!entry) {
      const id = numbers.get(definition.id)
      const variant = variants.get(id) ?? 0
      variants.set(id, variant + 1)
      entry = { id, variant, key: variant ? `${id}.${variant}` : `${id}`, users: [] }
      definitions.set(written, entry)
    }
    return entry
  }
  for (const [id, definition] of table) define(definition).users.push(numbers.get(id))

  const sources = [...spec.sourceCode].filter(([path]) => norm(path).startsWith(norm(models))).sort(([a], [b]) => (a < b ? -1 : 1))
  const paths = sources.map(([path]) => path)
  const chained = new Map(spec.modules.flatMap(module => [...links(module.declarations)]))
  const lineOf = id => (spec.sourceMap.get(chained.get(id) ?? id)?.start.line ?? -1) + 1
  const lines = [`# Generated by \`blueprint run test-models -- parse\`. Do not edit.`]
  for (const [path, code] of sources) {
    lines.push(`source ${createHash('sha256').update(code.replaceAll('\r\n', '\n')).digest('hex')} ${norm(relative(root, path))}`)
  }
  lines.push(`main ${main}`)
  if (!capture) {
    lines.push(`init ${text(roots.init)}`, `step ${text(roots.step)}`)
    for (const node of invariants) lines.push(`invariant ${node.name} ${lineOf(table.get(node.id).id)} ${text(node)}`)
  }
  const tests = [...spec.resolver.collector.definitionsByModule.get(main).values()].flat()
    .filter(definition => definition.kind === 'def' && isMatchingTest(undefined, definition.name))
  if (tests.length === 0) fail(`${name} has no witness.`)
  const witnesses = tests.map(test => `witness ${test.name} ${lineOf(test.id)} ${define(test).key}`)
  lines.push(...witnesses)
  const ordered = [...definitions].map(([written, entry]) => ({ written, ...entry })).sort((a, b) => a.id - b.id || a.variant - b.variant)
  for (const { key, users, written } of ordered) {
    lines.push(`def ${key} ${written}`)
    if (users.length > 0) lines.push(`use ${key} ${users.sort((a, b) => a - b).join(' ')}`)
  }
  for (const { name: owner, base, own } of owners.sort((a, b) => a.base - b.base)) {
    const place = spec.sourceMap.get(own[0])
    const source = place ? paths.indexOf(place.source) : -1
    if (source < 0) continue
    const changes = []
    let last = 0
    own.forEach((id, i) => {
      const line = lineOf(id)
      if (line > 0 && line !== last) changes.push(`${i + 1}:${(last = line)}`)
    })
    lines.push(`lines ${owner} ${source} ${base} ${changes.join(' ')}`)
  }
  return lines.join('\n') + '\n'
}

const named = dir => readdirSync(join(models, dir)).filter(f => f.endsWith('.qnt')).map(f => dir === '.' ? f.slice(0, -'.qnt'.length) : `${dir}/${f.slice(0, -'.qnt'.length)}`)
const every = [...named('.'), ...named('captures')].sort()
const args = process.argv.slice(2)
const check = args.includes('--check')
const requested = args.filter(arg => arg !== '--check').map(arg => norm(arg).replace(/^models\//, '').replace(/\.qnt$/, ''))
for (const name of requested) if (!every.includes(name)) fail(`There is no models/${name}.qnt.`)
const output = name => join(models, 'parsed', `${name}.txt`)
// A capture driver is parsed again with the rules it imports.
const selected = every.filter(name => requested.length === 0 || requested.some(r => r === name || `captures/${r}` === name))

mkdirSync(join(models, 'parsed', 'captures'), { recursive: true })
const stale = []
for (const name of selected) {
  const text = await parse(name)
  const current = existsSync(output(name)) && readFileSync(output(name), 'utf8') === text
  if (check && !current) stale.push(name)
  if (!check && !current) writeFileSync(output(name), text)
}
if (requested.length === 0) {
  for (const dir of ['parsed', 'parsed/captures']) {
    for (const file of readdirSync(join(models, dir)).filter(f => f.endsWith('.txt'))) {
      const name = norm(join(dir, file)).slice('parsed/'.length, -'.txt'.length)
      if (every.includes(name)) continue
      if (check) stale.push(name)
      else rmSync(output(name))
    }
  }
}
if (stale.length > 0) {
  fail(`Quint does not produce the parsed form of ${stale.join(', ')}. Run blueprint run test-models -- parse.`)
}
console.log(`${check ? 'Checked' : 'Parsed'} ${selected.length} models`)
