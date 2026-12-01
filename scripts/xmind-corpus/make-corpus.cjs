// Builds the Xmind import corpus (OPN-117) in Tests/NexusInterchangeTests/Fixtures/xmind-corpus.
//
//   cd scripts/xmind-corpus && npm ci && node make-corpus.cjs
//
// Zen files (content.json) come from Xmind's own open-source SDK (npm `xmind`, MIT,
// github.com/xmindltd/xmind-sdk-js). XMind 8 files (content.xml) are written by hand to the
// format XMind 8 saves. Neither is a file saved by the Xmind app: see the corpus README.
// Ids are random, so running this again rewrites every file.

const fs = require('fs')
const path = require('path')
const JSZip = require('jszip')
const { Workbook, Topic, Zipper } = require('xmind')
const { Theme } = require('xmind/dist/core/theme')

const out = path.resolve(__dirname, '../../Tests/NexusInterchangeTests/Fixtures/xmind-corpus')
const swatch = fs.readFileSync(path.join(__dirname, 'swatch.png'))
fs.mkdirSync(out, { recursive: true })

const S = (s) => `org.xmind.ui.${s}`

/// Sheets whose roots have three main topics with two subtopics each. The SDK keeps one
/// workbook per `createSheets` call, so a file's sheets are made together.
function sheets(wb, specs) {
  const made = wb.createSheets(specs.map(([title]) => ({ s: title, t: title })))
  return made.map(({ id }, i) => fill(wb.getSheet(id), specs[i][1]))
}

function sheet(wb, title, structure) {
  return sheets(wb, [[title, structure]])[0]
}

function fill(sh, structure) {
  const t = new Topic({ sheet: sh })
  for (const main of ['Plan', 'Build', 'Ship']) {
    t.on().add({ title: main })
    const id = t.cid(main)
    t.on(id).add({ title: `${main} one` }).add({ title: `${main} two` })
  }
  if (structure) sh.getRootTopic().changeStructureClass(S(structure))
  return { sh, t }
}

async function zen(name, build) {
  const wb = new Workbook()
  const files = build(wb) || {}
  const z = new Zipper({ path: out, workbook: wb, filename: name })
  for (const [k, v] of Object.entries(files)) z.updateManifestMetadata(k, v)
  await z.save()
  console.log(`${name}.xmind`)
}

const builds = {
  // The nine structures, one file each.
  'zen-mind-map': (wb) => {
    const { t } = sheet(wb, 'Mind map', 'map.unbalanced')
    t.on(t.cid('Plan')).note('Agree the scope first.')
    t.on(t.cid('Plan')).addLabel('Q1')
    t.on(t.cid('Build')).addLabel('Team')
    t.on(t.cid('Build')).marker({ groupId: 'priorityMarkers', markerId: 'priority-1' })
    t.on(t.cid('Ship')).marker({ groupId: 'flagMakers', markerId: 'flag-red' })
    t.find(t.cid('Ship')).addHref('https://example.com/launch')
    t.find(t.cid('Build')).collapseTopic()
  },
  'zen-logic-chart': (wb) => {
    const { sh, t } = sheet(wb, 'Logic chart', 'logic.right')
    sh.addRelationship({ end1Id: t.cid('Plan one'), end2Id: t.cid('Ship two'), title: 'feeds' })
    t.find(t.cid('Plan')).addBoundary({ range: '(0,1)', title: 'Scope' })
    t.find(t.cid('Build')).addBoundary({ range: 'master', title: 'Whole branch' })
  },
  'zen-brace-map': (wb) => {
    const { t } = sheet(wb, 'Brace map', 'brace.right')
    t.on(t.cid('Plan one')).summary({ title: 'Both plans', edge: t.cid('Plan two') })
  },
  'zen-org-chart': (wb) => {
    const { t } = sheet(wb, 'Org chart', 'org-chart.down')
    t.find(t.cid('Build')).addChildTopic({ title: 'Ask the team' }, { type: 'callout' })
  },
  'zen-tree-chart': (wb) => {
    const { sh } = sheet(wb, 'Tree chart', 'tree.right')
    sh.getRootTopic().addChildTopic({ title: 'Floating idea', position: { x: 300, y: 240 } }, { type: 'detached' })
  },
  'zen-timeline': (wb) => {
    sheet(wb, 'Timeline', 'timeline.horizontal')
  },
  'zen-fishbone': (wb) => {
    sheet(wb, 'Fishbone', 'fishbone.leftHeaded')
  },
  // The SDK's model knows the matrix only as `spreadsheet` (rows) and `spreadsheet.column`;
  // OpenNexus's exporter writes `matrix`. Both are here until an app-saved file settles it.
  'zen-matrix': (wb) => {
    sheets(wb, [
      ['Matrix', 'matrix'], ['Spreadsheet rows', 'spreadsheet'], ['Spreadsheet columns', 'spreadsheet.column'],
    ])
  },
  'zen-tree-table': (wb) => {
    sheet(wb, 'Tree table', 'treetable')
  },

  // Every left, up and alternative class the SDK lists, one sheet each.
  'zen-structure-variants': (wb) => {
    const classes = [
      'logic.left', 'map.clockwise', 'map.anticlockwise', 'map', 'map.floating', 'org-chart.up', 'tree.left',
      'timeline.vertical', 'timeline.horizontal.up', 'timeline.horizontal.down', 'fishbone.rightHeaded',
      'brace.left', 'logic-chart.right', 'logic-chart.left',
    ]
    sheets(wb, classes.map((c) => [c, c]))
  },
  // A mind map whose branches each take another structure, as Xmind allows.
  'zen-mixed-branches': (wb) => {
    const { t } = sheet(wb, 'Mixed branches', 'map.unbalanced')
    t.find(t.cid('Plan')).changeStructureClass(S('logic.right'))
    t.find(t.cid('Build')).changeStructureClass(S('fishbone.leftHeaded'))
    t.find(t.cid('Ship')).changeStructureClass(S('org-chart.down'))
  },

  // Topic contents.
  'zen-notes-labels-links': (wb) => {
    const { t } = sheet(wb, 'Notes and labels', 'map.unbalanced')
    t.on(t.cid('Plan')).note('Plain note\nwith two lines.')
    t.find(t.cid('Build')).addNotes({ realHTML: { content: '<p>Only <b>rich</b> text</p>' } })
    t.on(t.cid('Ship')).addLabel('Launch').addLabel('Q2')
    t.find(t.cid('Plan one')).addHref('https://example.com')
    t.find(t.cid('Plan two')).addHref('mailto:team@example.com')
    t.find(t.cid('Build one')).addHref(`xmind:#${t.cid('Ship two')}`)
    t.find(t.cid('Build two')).addHref('file:///Users/me/Documents/brief.pdf')
    t.find(t.cid('Ship one')).addHref('../brief.pdf')
    t.find(t.cid('Ship two')).addNumbering({ numberFormat: 'org.xmind.numbering.arabic', prependingNumbers: 'none' })
  },
  'zen-markers': (wb) => {
    const sh = wb.createSheet('Markers', 'Markers')
    const t = new Topic({ sheet: sh })
    const groups = {
      priorityMarkers: ['priority-1', 'priority-9'],
      smileyMarkers: ['smiley-laugh', 'smiley-cry'],
      taskMakers: ['task-start', 'task-half', 'task-done', 'task-pause'],
      flagMakers: ['flag-red', 'flag-yellow', 'flag-purple', 'flag-gray', 'flag-dark-green'],
      starMakers: ['star-yellow', 'star-red', 'star-green', 'star-gray'],
      peopleMakers: ['people-red', 'people-blue'],
      arrowMakers: ['arrow-right', 'arrow-refresh'],
      symbolMakers: [
        'symbol-question', 'symbol-exclam', 'symbol-attention', 'symbol-right', 'symbol-wrong', 'symbol-plus',
        'symbol-minus', 'symbol-info', 'symbol-pause', 'c_simbol-right', 'c_simbol-wrong', 'c_simbol-question',
        'c_simbol-exclam', 'c_simbol-info', 'c_simbol-plus', 'c_simbol-minus', 'c_symbol_heart', 'c_symbol_like',
      ],
      monthMakers: ['month-jan'],
      weekMakers: ['week-mon'],
      halfStarMarkers: ['half-star-red'],
      otherMarkers: ['other-calendar', 'other-lightbulb'],
    }
    for (const [groupId, ids] of Object.entries(groups)) {
      for (const markerId of ids) {
        t.on().add({ title: markerId })
        t.on(t.cid(markerId)).marker({ groupId, markerId })
      }
    }
  },
  'zen-relationships-boundaries-summaries': (wb) => {
    const { sh, t } = sheet(wb, 'Elements', 'logic.right')
    sh.addRelationship({ end1Id: t.cid('Plan'), end2Id: t.cid('Ship'), title: 'informs' })
    sh.addRelationship({ end1Id: t.cid('Build one'), end2Id: t.cid('Build two') })
    t.find(t.cid('Plan')).addBoundary({ range: '(0,1)', title: 'Both' })
    t.find(t.cid('Ship')).addBoundary({ range: '(0,0)' })
    t.find(t.cid('Build')).addBoundary({ range: 'master' })
    t.on(t.cid('Ship one')).summary({ title: 'Release', edge: t.cid('Ship two') })
    t.find(t.cid('Plan')).addChildTopic({ title: 'Note this' }, { type: 'callout' })
  },
  'zen-images-attachments': (wb) => {
    const { t } = sheet(wb, 'Images', 'map.unbalanced')
    const key = t.on(t.cid('Plan')).image({ width: '40', height: '40' })
    t.find(t.cid('Build')).addHref('xap:attachments/brief.txt')
    t.find(t.cid('Ship')).addImage({ src: 'xap:resources/missing.png' })
    return { [key]: swatch, 'attachments/brief.txt': Buffer.from('Launch brief\n') }
  },
  'zen-multiple-sheets-themes': (wb) => {
    const made = sheets(wb, [
      ['Robust', 'map.unbalanced'], ['Snowbrush', 'logic.right'], ['Business', 'org-chart.down'],
    ])
    // `Workbook.theme` themes the last sheet made, whatever title it's given.
    for (const [i, themeName] of ['robust', 'snowbrush', 'business'].entries()) {
      made[i].sh.changeTheme(new Theme({ themeName }).data)
    }
  },
}

// MARK: XMind 8 (content.xml)

const NS =
  'xmlns="urn:xmind:xmap:xmlns:content:2.0" xmlns:fo="http://www.w3.org/1999/XSL/Format" ' +
  'xmlns:svg="http://www.w3.org/2000/svg" xmlns:xhtml="http://www.w3.org/1999/xhtml" ' +
  'xmlns:xlink="http://www.w3.org/1999/xlink" version="2.0"'

let n = 0
const id = (p) => `${p}${++n}`

/// `<topic>` with three main topics of two subtopics each; `extra(title)` adds inner XML.
function x8topics(prefix, extra = () => '') {
  return ['Plan', 'Build', 'Ship']
    .map((m) => {
      const kids = [`${m} one`, `${m} two`]
        .map((k) => `<topic id="${prefix}-${k.replace(' ', '-')}"><title>${k}</title>${extra(k)}</topic>`)
        .join('')
      return `<topic id="${prefix}-${m}"><title>${m}</title>${extra(m)}<children><topics type="attached">${kids}</topics></children></topic>`
    })
    .join('')
}

function x8sheet(title, structure, { extra, inner = '', after = '', theme } = {}) {
  const p = id('t')
  const cls = structure ? ` structure-class="org.xmind.ui.${structure}"` : ''
  return (
    `<sheet id="${id('s')}"${theme ? ` theme="${theme}"` : ''}><title>${title}</title>` +
    `<topic id="${p}"${cls}><title>${title}</title><children><topics type="attached">${x8topics(p, extra)}</topics>${inner}</children></topic>` +
    `${after}</sheet>`
  )
}

async function x8(name, sheets, files = {}) {
  const zip = new JSZip()
  zip.file('content.xml', `<?xml version="1.0" encoding="UTF-8" standalone="no"?><xmap-content ${NS}>${sheets.join('')}</xmap-content>`)
  zip.file('META-INF/manifest.xml', '<?xml version="1.0" encoding="UTF-8" standalone="no"?><manifest xmlns="urn:xmind:xmap:xmlns:manifest:1.0"><file-entry full-path="content.xml" media-type="text/xml"/></manifest>')
  zip.file('meta.xml', '<?xml version="1.0" encoding="UTF-8" standalone="no"?><meta xmlns="urn:xmind:xmap:xmlns:meta:2.0" version="2.0"/>')
  for (const [k, v] of Object.entries(files)) zip.file(k, v)
  fs.writeFileSync(path.join(out, `${name}.xmind`), await zip.generateAsync({ type: 'nodebuffer', compression: 'DEFLATE' }))
  console.log(`${name}.xmind`)
}

const x8builds = {
  // The structures XMind 8 offers, one sheet each.
  'xmind8-structures': () => [
    x8sheet('Map', 'map.unbalanced'), x8sheet('Map clockwise', 'map.clockwise'), x8sheet('Logic', 'logic.right'),
    x8sheet('Logic left', 'logic.left'), x8sheet('Org chart', 'org-chart.down'), x8sheet('Org chart up', 'org-chart.up'),
    x8sheet('Tree', 'tree.right'), x8sheet('Tree left', 'tree.left'), x8sheet('Timeline', 'timeline.horizontal'),
    x8sheet('Timeline vertical', 'timeline.vertical'), x8sheet('Fishbone', 'fishbone.leftHeaded'),
    x8sheet('Fishbone right', 'fishbone.rightHeaded'), x8sheet('Spreadsheet', 'spreadsheet'),
  ],
  'xmind8-topic-contents': () => [
    x8sheet('Contents', 'map.unbalanced', {
      extra: (t) =>
        ({
          Plan: '<notes><plain>Plain note</plain><html><xhtml:p>Plain note</xhtml:p></html></notes><labels><label>Q1</label><label>Team</label></labels>',
          Build: '<notes><html><xhtml:p>Only <xhtml:strong>rich</xhtml:strong> text</xhtml:p></html></notes>',
          Ship: '<marker-refs><marker-ref marker-id="priority-1"/><marker-ref marker-id="flag-red"/><marker-ref marker-id="smiley-laugh"/><marker-ref marker-id="star-green"/><marker-ref marker-id="other-lightbulb"/></marker-refs>',
          'Plan one': '<xhtml:img xhtml:src="xap:attachments/swatch.png" svg:width="40" svg:height="40"/>',
        })[t] || '',
    }),
  ],
  'xmind8-elements': () => {
    const s = id('t')
    return [
      `<sheet id="${id('s')}"><title>Elements</title><topic id="${s}" structure-class="org.xmind.ui.logic.right"><title>Elements</title>` +
        `<children><topics type="attached">` +
        `<topic id="${s}-a"><title>Plan</title><children><topics type="attached"><topic id="${s}-a1"><title>Plan one</title></topic><topic id="${s}-a2"><title>Plan two</title></topic></topics>` +
        `<topics type="summary"><topic id="${s}-sum"><title>Both plans</title></topic></topics>` +
        `<topics type="callout"><topic id="${s}-call"><title>Check this</title></topic></topics></children>` +
        `<boundaries><boundary id="${s}-b1" range="(0,1)"><title>Scope</title></boundary><boundary id="${s}-b2" range="master"/></boundaries>` +
        `<summaries><summary id="${s}-s1" range="(0,1)" topic-id="${s}-sum"/></summaries></topic>` +
        `<topic id="${s}-b" xlink:href="xap:attachments/brief.txt"><title>Build</title></topic>` +
        `<topic id="${s}-c" xlink:href="file:/Users/me/brief.pdf"><title>Ship</title></topic>` +
        `</topics><topics type="detached"><topic id="${s}-f"><title>Floating</title><position svg:x="200" svg:y="160"/></topic></topics></children></topic>` +
        `<relationships><relationship id="${s}-r1" end1="${s}-a1" end2="${s}-b"><title>feeds</title></relationship><relationship id="${s}-r2" end1="${s}-a" end2="${s}-gone"/></relationships>` +
        `</sheet>`,
      x8sheet('Second sheet', 'org-chart.down'),
    ]
  },
  // styles.xml (a theme and a topic style), comments.xml and a legend.
  'xmind8-styles-comments': () => {
    const s = id('t')
    return [
      `<sheet id="${id('s')}" theme="th1" style-id="st-map"><title>Styled</title><topic id="${s}" structure-class="org.xmind.ui.map.unbalanced"><title>Styled</title>` +
        `<children><topics type="attached"><topic id="${s}-a" style-id="st-topic"><title>Orange topic</title></topic><topic id="${s}-b"><title>Commented</title>` +
        `<marker-refs><marker-ref marker-id="priority-1"/></marker-refs></topic></topics></children></topic>` +
        `<legend visibility="visible"><position svg:x="400" svg:y="300"/><marker-descriptions><marker-description marker-id="priority-1" description="Do first"/></marker-descriptions></legend>` +
        `</sheet>`,
    ]
  },
}

const x8styles =
  '<?xml version="1.0" encoding="UTF-8" standalone="no"?><xmap-styles xmlns="urn:xmind:xmap:xmlns:style:2.0" ' +
  'xmlns:fo="http://www.w3.org/1999/XSL/Format" xmlns:svg="http://www.w3.org/2000/svg" version="2.0"><styles>' +
  '<style id="st-topic" type="topic"><topic-properties svg:fill="#F2A93B" fo:color="#1A1A1A" shape-class="org.xmind.topicShape.roundedRect"/></style>' +
  '<style id="st-map" type="map"><map-properties svg:fill="#FFFDF5"/></style></styles><master-styles>' +
  '<style id="th1" name="Corpus theme" type="theme"><default-style style-family="centralTopic" style-id="st-central"/>' +
  '<default-style style-family="mainTopic" style-id="st-main"/></style></master-styles><automatic-styles>' +
  '<style id="st-central" type="topic"><topic-properties svg:fill="#1E6FB8" fo:color="#FFFFFF"/></style>' +
  '<style id="st-main" type="topic"><topic-properties svg:fill="#EAF2FB" line-color="#1E6FB8"/></style>' +
  '</automatic-styles></xmap-styles>'

const x8comments = (sheetFile) =>
  '<?xml version="1.0" encoding="UTF-8" standalone="no"?><comments xmlns="urn:xmind:xmap:xmlns:comments:2.0" version="2.0">' +
  `<comment object-id="${sheetFile}" author="Ana" time="1700000000000"><content>Check the dates</content></comment></comments>`

const x8files = {
  'xmind8-topic-contents': { 'attachments/swatch.png': swatch },
  'xmind8-elements': { 'attachments/brief.txt': 'Launch brief\n' },
  'xmind8-styles-comments': { 'styles.xml': x8styles },
}

;(async () => {
  for (const [name, build] of Object.entries(builds)) await zen(name, build)
  for (const [name, build] of Object.entries(x8builds)) {
    const sheets = build()
    const files = { ...x8files[name] }
    // The comment names the commented topic's id, which the build just numbered.
    const commented = sheets.join('').match(/<topic id="([^"]+)"><title>Commented</)
    if (commented) files['comments.xml'] = x8comments(commented[1])
    await x8(name, sheets, files)
  }
})()
