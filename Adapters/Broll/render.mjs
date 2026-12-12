import { spawn, execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdir, mkdtemp, readFile, rm, link, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { createServer } from 'node:http'
import { once } from 'node:events'
import { build } from 'esbuild'
import { chromium } from 'playwright-core'

const archiveMembers = [
  'animations-v3.jsx', 'broll-kit.jsx', 'broll-screens-a.jsx', 'broll-screens-b.jsx',
  'broll-screens-c.jsx', 'broll.jsx', 'broll-recipes.jsx',
]
const supportedFormats = { '16:9': [1920, 1080], '9:16': [1080, 1920], '1:1': [1080, 1080] }
const ffmpeg = process.env.VIDEO_ENGINE_FFMPEG || '/opt/homebrew/bin/ffmpeg'

function rewriteAssets(node, assets, pins) {
  if (!node || typeof node !== 'object') return
  for (const [name, value] of Object.entries(node)) {
    if (['src', 'image'].includes(name) && typeof value === 'string' && value) {
      const match = /^asset:([0-9a-f]{64})$/.exec(value)
      if (!match || !assets[match[1]]) throw new Error('Reference imported local media with asset:<SHA256>.')
      const video = node.mediaType === 'video'
      const token = createHash('sha256').update(value + (video ? ':video' : ':still')).digest('hex')
      pins.set(token, { file: assets[match[1]], video })
      node[name] = video ? `video-frame:${token}` : `/asset/${token}`
    } else if (value && typeof value === 'object') {
      rewriteAssets(value, assets, pins)
    }
  }
}

async function run() {
  const [archive, payloadFile, destination] = process.argv.slice(2)
  if (!archive || !payloadFile || !destination) throw new Error('Pass the source archive, scene payload, and output .mov.')
  const { scene, assets } = JSON.parse(await readFile(payloadFile, 'utf8'))
  const config = JSON.parse(Buffer.from(scene.config, 'base64'))
  const size = supportedFormats[scene.format]
  if (!size || !Number.isInteger(scene.frames) || scene.frames < 1 || scene.frames > 1500) {
    throw new Error('The scene dimensions or frame count are outside the supported range.')
  }

  const listing = new Set(execFileSync('/usr/bin/unzip', ['-Z1', archive], { encoding: 'utf8', maxBuffer: 65_536 }).trim().split('\n'))
  const members = archiveMembers.filter(name => listing.has(name))
  if (archiveMembers.some(name => name !== 'broll-screens-c.jsx' && !listing.has(name))) {
    throw new Error('This archive is missing required B-Roll Studio source.')
  }
  const scripts = members.map(name => {
    let src = execFileSync('/usr/bin/unzip', ['-p', archive, name], { encoding: 'utf8', maxBuffer: 1_048_576 })
    if (name === 'broll.jsx') {
      const start = src.indexOf('function BrMedia(')
      const end = src.indexOf('\nfunction BrWindow(', start)
      if (start < 0 || end < 0) throw new Error('Unknown embedded media renderer. Qualify this archive version.')
      src = src.slice(0, start) + `function BrMedia({ src }) {
        const match = /^video-frame:([0-9a-f]{64})$/.exec(src);
        const image = match ? '/frame/' + match[1] + '/' + window.studioFrame : src;
        return <img src={image} style={{ width: 1280, display: 'block' }} />;
      }\n` + src.slice(end)
    }
    return src
  }).join('\n')
  const pins = new Map()
  rewriteAssets(config, assets, pins)
  const entry = `import React from 'react';
import {createRoot} from 'react-dom/client';
import {flushSync} from 'react-dom';
${scripts}
const root = createRoot(document.getElementById('stage'));
window.renderStudioFrame = (config, frame) => {
  window.studioFrame = frame;
  flushSync(() => root.render(<BRollFrame config={config} t={frame / 25} />));
};`
  const result = await build({ stdin: { contents: entry, resolveDir: dirname(fileURLToPath(import.meta.url)), loader: 'jsx' },
    bundle: true, write: false, define: { 'process.env.NODE_ENV': '"production"' }, format: 'iife' })
  const temp = await mkdtemp(join(tmpdir(), 'video-engine-broll-'))
  let server, browser, encoder, completion
  try {
    for (const [token, asset] of pins) {
      if (!asset.video) continue
      const folder = join(temp, token)
      await mkdir(folder)
      await ffmpegRun(['-v', 'error', '-protocol_whitelist', 'file,pipe', '-i', asset.file,
        '-vf', 'fps=25,scale=1280:-2,tpad=stop_mode=clone:stop_duration=60', '-frames:v', String(scene.frames),
        '-threads', '1', '-q:v', '3', join(folder, '%06d.jpg')])
    }
    const script = result.outputFiles[0].contents
    const pageHTML = '<!doctype html><meta charset=utf-8><title>Video Engine B-roll</title><style>body{margin:0;overflow:hidden}</style><div id="stage"></div><script src="/runtime.js"></script>'
    server = createServer(async (request, response) => {
      const path = request.url
      try {
        if (path === '/') { response.writeHead(200, { 'Content-Type': 'text/html' }).end(pageHTML); return }
        if (path === '/runtime.js') { response.writeHead(200, { 'Content-Type': 'text/javascript' }).end(script); return }
        const frame = /^\/frame\/([0-9a-f]{64})\/(\d+)$/.exec(path)
        if (frame && pins.get(frame[1])?.video && Number(frame[2]) < scene.frames) {
          const name = String(Number(frame[2]) + 1).padStart(6, '0') + '.jpg'
          response.writeHead(200, { 'Content-Type': 'image/jpeg' }).end(await readFile(join(temp, frame[1], name)))
          return
        }
        const asset = /^\/asset\/([0-9a-f]{64})$/.exec(path)
        if (asset && pins.has(asset[1]) && !pins.get(asset[1]).video) {
          response.end(await readFile(pins.get(asset[1]).file))
          return
        }
        response.writeHead(404).end()
      } catch {
        response.writeHead(500).end()
      }
    })
    server.listen(0, '127.0.0.1')
    await once(server, 'listening')
    const home = `http://127.0.0.1:${server.address().port}`
    browser = await chromium.launch({ executablePath: process.env.VIDEO_ENGINE_CHROME ||
      '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', headless: true })
    const context = await browser.newContext({ viewport: { width: size[0], height: size[1] }, serviceWorkers: 'block' })
    await context.route('**/*', route => new URL(route.request().url()).origin === home ? route.continue() : route.abort())
    const page = await context.newPage()
    await page.goto(home)
    await page.waitForFunction(() => typeof window.renderStudioFrame === 'function')
    const staged = join(temp, 'plate.mov')
    encoder = spawn(ffmpeg, ['-v', 'error', '-f', 'image2pipe', '-r', '25', '-c:v', 'png', '-i', 'pipe:0',
      '-an', '-c:v', 'prores_ks', '-profile:v', '2', '-threads', '2', '-pix_fmt', 'yuv422p10le', staged], {
      stdio: ['pipe', 'ignore', 'inherit'],
    })
    completion = once(encoder, 'exit')
    for (let frame = 0; frame < scene.frames; frame++) {
      await page.evaluate(async ({ config, frame }) => {
        window.renderStudioFrame(config, frame)
        await document.fonts.ready
        await Promise.all([...document.images].map(image => image.decode()))
      }, { config, frame })
      const png = await page.screenshot({ type: 'png', animations: 'disabled', timeout: 10000 })
      if (!encoder.stdin.write(png)) await once(encoder.stdin, 'drain')
    }
    encoder.stdin.end()
    const [code] = await completion
    if (code !== 0) throw new Error('The B-roll plate encoder failed.')
    // Link only once to preserve a previously delivered file.
    await link(staged, destination).catch(async error => {
      if (error.code !== 'EXDEV') throw error
      await writeFile(destination, await readFile(staged), { flag: 'wx' })
    })
  } finally {
    if (encoder && encoder.exitCode === null) { encoder.kill(); await completion?.catch(() => {}) }
    await browser?.close()
    if (server?.listening) await new Promise(resolve => server.close(resolve))
    await rm(temp, { recursive: true, force: true })
  }
}

async function ffmpegRun(args) {
  const process = spawn(ffmpeg, args, { stdio: ['ignore', 'ignore', 'inherit'] })
  const [code] = await once(process, 'exit')
  if (code !== 0) throw new Error('Could not decode the embedded screen source.')
}

run().catch(error => {
  process.stderr.write(`B-roll render failed: ${error.message}\n`)
  process.exitCode = 1
})
