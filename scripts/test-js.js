#!/usr/bin/env node
// 校验内嵌聊天页 JS：语法检查 + Markdown 增量渲染与整段渲染结果一致。
// 用法：node scripts/test-js.js
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const swift = fs.readFileSync(path.join(root, 'Sources/OllamaFloat/LocalHTML.swift'), 'utf8');
const htmlMatch = swift.match(/#"""\n([\s\S]*?)\n\s*"""#/);
if (!htmlMatch) {
  console.error('未找到 LocalHTML 的内嵌 HTML');
  process.exit(1);
}
const html = htmlMatch[1];
const scripts = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1]);
if (scripts.length === 0) {
  console.error('未找到 <script>');
  process.exit(1);
}
const js = scripts.join('\n');

// 只编译、不执行：能发现语法错误（顶层引用了 document 也没关系）
try {
  new Function(js);
} catch (err) {
  console.error('JS 语法错误：', err.message);
  process.exit(1);
}

// 提取纯函数，验证增量渲染结果与 endAI 的整段渲染一致
function grab(name) {
  const start = js.indexOf('function ' + name + '(');
  if (start < 0) throw new Error('缺少函数 ' + name);
  const brace = js.indexOf('{', start);
  let depth = 0;
  for (let i = brace; i < js.length; i++) {
    if (js[i] === '{') depth++;
    else if (js[i] === '}') {
      depth--;
      if (depth === 0) return js.slice(start, i + 1);
    }
  }
  throw new Error('函数未闭合：' + name);
}

const pure = ['escapeHtml', 'stripThink', 'renderInline', 'isTableSep', 'splitTableRow', 'isTableRow', 'renderMarkdown', 'stableCut']
  .map(grab)
  .join('\n');

const harness = `
${pure}
function incremental(raw) {
  var out = ''; var stable = 0; var painted = false;
  for (var n = 0; n <= raw.length; n++) {
    var cur = raw.slice(0, n);
    var cut = stableCut(cur, stable);
    if (cut > stable) {
      var seg = cur.slice(stable, cut);
      var leadingBlank = !painted && /^\\s*$/.test(seg);
      var html = leadingBlank ? '' : renderMarkdown(seg);
      if (html === '<br>') html = '';
      if (!leadingBlank && /(^|\\n)[ \\t]*\\n$/.test(seg)) html += '<br>';
      if (html) { out += html; painted = true; }
      stable = cut;
    }
  }
  return out + renderMarkdown(raw.slice(stable));
}
const samples = ${JSON.stringify([
  '你好',
  '第一段\n第二行',
  '第一段\n\n第二段',
  '第一段\n\n第二段\n\n第三段\n',
  '# 标题\n正文\n\n- a\n- b\n\n结尾',
  '说明：\n```python\nprint(1)\nprint(2)\n```\n\n完成',
  '说明：\n```python\nprint(1)\n\nprint(2)\n```',
  '```\ncode\n```\nnext',
  '- a\n- b\n- c',
  '1. 一\n2. 二\n\n后文',
  '> 引用第一行\n> 第二行\n\n正文',
  '一段 **粗体** 和 `code`\n\n下一段 [链接](https://example.com)',
  '\n\n开头前有空行\n\n\n中间多个空行\n\n结尾',
  'a\n\n\n\nb',
  '说明\n```js\nvar a=1;\n\nvar b=2;\n```\n后文\n\n```\n第二块\n```\n\n结束',
  '| 名称 | 值 |\n| --- | --- |\n| A | 1 |\n| B | 2 |\n\n后文',
  '前文\n\n| 项目 | 说明 | 备注 |\n| :--- | :---: | ---: |\n| foo | **粗体** | `x` |\n| bar | 第二行 | 2 |',
  '| only | header |\nno separator line'
])};
let bad = 0;
samples.forEach(function(s, idx) {
  const full = renderMarkdown(s);
  const inc = incremental(s);
  if (full !== inc) {
    bad++;
    console.error('不一致 #' + idx + ' ' + JSON.stringify(s));
    console.error('  整段: ' + JSON.stringify(full));
    console.error('  增量: ' + JSON.stringify(inc));
  }
});
if (bad > 0) process.exit(2);
console.log('JS 语法通过，Markdown 增量渲染一致（' + samples.length + ' 个样例）');
`;

new Function(harness)();
