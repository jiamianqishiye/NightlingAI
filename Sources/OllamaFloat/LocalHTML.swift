import Foundation

/// 聊天消息区使用的内嵌 HTML：样式区分、轻量 Markdown 排版、打字机队列、过滤 qwen3 思考链
enum LocalHTML {
    static let string = #"""
    <!DOCTYPE html>
    <html lang="zh">
    <head>
    <meta charset="utf-8">
    <style>
      /* 视觉 token：bg 三层级（跟随悬浮球暗紫玻璃）/ 主色亮紫 / 文字两级 */
      html, body { margin:0; padding:0; background:#181420; color:#e9e9ec;
                   font:13px/1.55 -apple-system, "PingFang SC", "Helvetica Neue", sans-serif; }
      /* 右侧留出导航条空间，内容不与圆点重叠 */
      #messages { padding:14px 36px 16px 16px; }
      .msg { display:flex; margin:0 0 18px; animation:pop .18s ease-out; }
      .msg.user { justify-content:flex-end; }
      .msg.assistant { justify-content:flex-start; }
      .bubble { max-width:100%; padding:0; border-radius:0; word-break:break-word;
                white-space:normal; position:relative; }
      /* 用户消息：右侧紫色气泡；助手消息：左侧深色气泡（保留可见边框） */
      .msg.user .bubble { background:#6c4bd3; color:#fff; padding:9px 13px;
                          border-radius:16px; border-bottom-right-radius:5px; }
      .msg.assistant .bubble { background:#241d30; color:#e9e9ec; padding:10px 13px;
                               border:1px solid rgba(255,255,255,0.06);
                               border-radius:16px; border-bottom-left-radius:5px; }
      .bubble a { color:#c4b5fd; }
      pre { margin:10px 0 6px; background:#15111f; border:1px solid rgba(255,255,255,0.07);
            padding:10px 12px; border-radius:10px; overflow-x:auto; }
      code.inline { background:rgba(178,112,246,0.16); padding:1px 5px; border-radius:5px;
                    font-family:Menlo, Consolas, monospace; font-size:12px; }
      pre code { font-family:Menlo, Consolas, monospace; font-size:12px; line-height:1.55; }
      /* Markdown 块级元素：标题 / 列表 / 引用 */
      .bubble h1, .bubble h2, .bubble h3, .bubble h4, .bubble h5, .bubble h6 {
        margin:10px 0 4px; line-height:1.35; font-weight:600; }
      .bubble h1 { font-size:17px; }
      .bubble h2 { font-size:15px; }
      .bubble h3 { font-size:14px; }
      .bubble h4, .bubble h5, .bubble h6 { font-size:13px; }
      .bubble ul, .bubble ol { margin:6px 0; padding-left:20px; }
      .bubble li { margin:2px 0; }
      .bubble blockquote { margin:6px 0; padding:4px 10px;
        border-left:3px solid rgba(178,112,246,0.45); color:#b9b9c0;
        background:rgba(178,112,246,0.06); border-radius:0 6px 6px 0; }
      /* Markdown 表格 */
      .bubble table { border-collapse:collapse; margin:8px 0; font-size:12px; width:100%; max-width:100%; }
      .bubble th, .bubble td { border:1px solid rgba(178,112,246,0.25); padding:5px 8px;
        text-align:left; vertical-align:top; word-break:break-word; }
      .bubble th { background:rgba(178,112,246,0.14); color:#efeaff; font-weight:600; }
      .bubble tr:nth-child(even) td { background:rgba(255,255,255,0.02); }
      /* 状态栏 = 每次对话结尾：状态文字在左，重试/重新生成/编辑按钮跟在后面 */
      #statusbar { padding:0 16px 8px; min-height:20px; display:flex; align-items:center; gap:8px; }
      #status { flex:1; font-size:11px; line-height:1.45; color:#8d849e; }
      /* 动作按钮默认隐藏，由原生侧按需加 .show；放在对话末尾而不是输入卡片里 */
      .actionBtn, #retryBtn { display:none; flex:0 0 auto; align-items:center; justify-content:center;
        padding:2px 9px; font-size:11px; line-height:1.6; color:#b9a7e8;
        background:rgba(178,112,246,.10); border:1px solid rgba(178,112,246,.22);
        border-radius:10px; cursor:pointer; }
      .actionBtn.show, #retryBtn.show { display:inline-flex; }
      .actionBtn:hover, #retryBtn:hover { background:rgba(178,112,246,.20); color:#e9e0ff; }
      /* 气泡复制按钮：悬停该条消息时出现，复制原始 Markdown 文本 */
      .copyBtn { position:absolute; top:3px; right:5px; display:none; padding:0 8px;
                 font-size:11px; line-height:1.8; border-radius:6px;
                 border:1px solid rgba(255,255,255,.18); background:rgba(0,0,0,.4);
                 color:#cfcfda; cursor:pointer; }
      .msg:hover .copyBtn { display:block; }
      .copyBtn:hover { background:#a05cf0; color:#fff; }
      /* AI 消息纵向容器：思考过程在上、正文在下；助手占满宽度，用户限宽右对齐 */
      .msg-stack { display:flex; flex-direction:column; align-items:flex-start; max-width:100%; }
      .msg.user .msg-stack { align-items:flex-end; max-width:86%; }   /* 用户消息右对齐 */
      .msg-stack .bubble { max-width:100%; }   /* 宽度由 stack 统一约束 */
      /* 附件：图片缩略图 + 文件 chip，位于气泡上方 */
      .attach-box { display:flex; flex-wrap:wrap; gap:6px; margin-bottom:6px; max-width:100%; }
      .msg.user .attach-box { justify-content:flex-end; }
      .attach-img { max-width:180px; max-height:180px; border-radius:10px; display:block; }
      .attach-chip { background:#3a3350; color:#e9e9ec; border-radius:8px; padding:3px 8px;
                     font-size:12px; max-width:220px; overflow:hidden; text-overflow:ellipsis;
                     white-space:nowrap; }
      .msg.user .attach-chip { background:#6d4bb0; }
      /* 思考过程区：灰色小字，位于正文上方，可点开收起 */
      .thinking-box { width:100%; box-sizing:border-box; margin:0 0 6px; padding:6px 10px; border-radius:10px;
                background:rgba(178,112,246,0.08); border:1px solid rgba(178,112,246,0.14);
                font-size:11px; line-height:1.5; color:#9a8fb0; }
      .thinking-head { font-weight:600; color:#b3a6cf; cursor:pointer; user-select:none;
                 display:flex; align-items:center; gap:5px; }
      .thinking-chev { display:inline-block; font-size:9px; color:#8a7ca8; transition:transform .15s; }
      .thinking-box.collapsed .thinking-chev { transform:rotate(-90deg); }   /* 折叠时箭头朝右 */
      .thinking-body { white-space:pre-wrap; margin-top:2px; }
      .thinking-box.collapsed .thinking-body { display:none; }
      /* 右侧对话进度导航：垂直居中，圆点过多时封顶高度并可用箭头滚动 */
      #nav { position:fixed; right:4px; top:50%; transform:translateY(-50%);
             width:22px; max-height:calc(100% - 16px);
             display:flex; flex-direction:column; align-items:center; z-index:5; }
      /* 最多约 15 个点（15×11 + 14×6 + 内边距 ≈ 260px） */
      #dots { width:100%; max-height:260px; flex:0 1 auto; overflow-y:auto;
              display:flex; flex-direction:column; scrollbar-width:none; }
      #dots::-webkit-scrollbar { display:none; }
      .navArrow { width:18px; height:14px; flex:0 0 auto; margin:0; padding:0;
                  border:none; background:transparent; color:rgba(255,255,255,.42);
                  font-size:10px; line-height:1; cursor:pointer; }
      .navArrow:hover { color:#a05cf0; }
      .navArrow.hidden { visibility:hidden; }   /* 保留占位，显隐不跳动 */
      #dotsInner { position:relative; display:flex; flex-direction:column;
                   align-items:center; gap:6px; padding:2px 0; }
      .navdot { width:11px; height:11px; padding:0; flex:0 0 auto; cursor:pointer;
                border-radius:50%; border:1px solid rgba(255,255,255,.22);
                background:rgba(255,255,255,.20); transition:transform .15s, background .15s, box-shadow .15s; }
      .navdot.user { background:rgba(160,92,240,.55); border-color:rgba(160,92,240,.55); }
      .navdot:hover { background:rgba(255,255,255,.45); transform:scale(1.25); }
      .navdot.active { background:#a05cf0; border-color:#fff; transform:scale(1.45);
                       box-shadow:0 0 6px rgba(160,92,240,.7); }
      #toBottom { width:20px; height:20px; flex:0 0 auto; margin-top:6px; padding:0;
                  border-radius:50%; border:1px solid rgba(255,255,255,.2);
                  background:rgba(40,40,44,.85); color:#9aa0aa; font-size:11px; cursor:pointer; }
      #toBottom:hover { background:#a05cf0; color:#fff; }
      /* 圆点悬浮提示浮层：独立于导航滚动区，显示用户提问原文 */
      #navtip { position:fixed; z-index:20; max-width:210px; padding:5px 9px;
                background:#2a2338; color:#e9e9ec; border:1px solid rgba(178,112,246,.18);
                border-radius:6px; font-size:11px; line-height:1.4;
                white-space:nowrap; overflow:hidden; text-overflow:ellipsis;
                pointer-events:none; opacity:0; transition:opacity .12s;
                box-shadow:0 4px 12px rgba(0,0,0,.35); }
      #navtip.show { opacity:1; }
      .cursor::after { content:"▍"; animation:blink 1s step-end infinite; }
      @keyframes blink { 50% { opacity:0; } }
      @keyframes pop { from { opacity:0; transform:translateY(4px); } }
      /* 细滚动条：贴内容区右缘，悬停加深 */
      ::-webkit-scrollbar { width:6px; height:6px; }
      ::-webkit-scrollbar-thumb { background:rgba(255,255,255,0.16); border-radius:3px; }
      ::-webkit-scrollbar-thumb:hover { background:rgba(255,255,255,0.28); }
      ::-webkit-scrollbar-track { background:transparent; }
      @media (prefers-reduced-motion: reduce) {
        .msg { animation:none; }
        .cursor::after { animation:none; }
      }
    </style>
    </head>
    <body>
    <div id="messages"></div>
    <div id="statusbar"><span id="status"></span><button id="retryBtn" title="重试上一条提问">↺ 重试</button><button id="regenBtn" class="actionBtn" title="重新生成上一条回复">↻ 重新生成</button><button id="editBtn" class="actionBtn" title="把上一条提问放回输入框修改">✎ 编辑上一条</button></div>
    <div id="nav"><button id="navUp" class="navArrow hidden" title="向上查看更多">▲</button><div id="dots"><div id="dotsInner"></div></div><button id="navDown" class="navArrow hidden" title="向下查看更多">▼</button><button id="toBottom" title="跳到最新消息">↓</button></div>
    <div id="navtip"></div>
    <script>
    var messagesEl = document.getElementById('messages');
    var statusEl   = document.getElementById('status');
    var dotsInner  = document.getElementById('dotsInner');
    var dotsBox    = document.getElementById('dots');
    var navTip     = document.getElementById('navtip');
    var navUp      = document.getElementById('navUp');
    var navDown    = document.getElementById('navDown');
    var currentBubble = null;
    var currentRaw = '';
    var typeQueue = [];
    var pumping = false;
    // 增量渲染游标：空行前的段落渲染一次后不再重复；最后一段随打字重渲
    var stableLen = 0;
    var lastPaintAt = 0;     // 上次重渲时间，流式时做 40ms 节流
    var blocksEl = null;     // 已完成段落的容器（只追加，不重渲）
    var liveEl = null;       // 当前未闭合段落（每次只重渲这一小段）
    var paintedAny = false;  // 是否已经渲染过正文（用于丢弃回复开头的空行）
    var thinkingEl = null;   // 当前这一轮的思考过程区
    // 各轮状态重置点

    function escapeHtml(s) {
      return String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;')
                      .replace(/>/g,'&gt;').replace(/"/g,'&quot;');
    }

    // qwen3 等推理模型会输出 <think>...</think>，默认只展示最终答案
    function stripThink(s) {
      s = String(s).replace(/<think>[\s\S]*?<\/think>/g, '');
      s = s.replace(/<think>[\s\S]*$/g, '');
      return s.replace(/^\s+|\s+$/g, '');
    }

    // 行内格式：行内代码 / 粗体 / 链接（先代码防其内容被二次加工）
    function renderInline(t) {
      t = t.replace(/`([^`\n]+)`/g, '<code class="inline">$1</code>');
      t = t.replace(/\*\*([^*\n]+)\*\*/g, '<strong>$1</strong>');
      t = t.replace(/\[([^\]\n]+)\]\((https?:\/\/[^\s)]+)\)/g, '<a href="$2">$1</a>');
      return t;
    }

    // 轻量 Markdown：代码块 / 标题 / 表格 / 有序无序列表 / 引用块 / 行内格式 / 段落
    // 逐行解析，连续同类行归组（列表项合并进一个 ul/ol，引用行合并进一个 blockquote）
    function isTableSep(line) {
      return /^\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)+\|?$/.test(line.trim());
    }
    function splitTableRow(line) {
      var t = line.trim();
      if (t.charAt(0) === '|') t = t.slice(1);
      if (t.slice(-1) === '|') t = t.slice(0, -1);
      return t.split('|').map(function(c) { return c.trim(); });
    }
    function isTableRow(line) {
      var t = line.trim();
      return t.indexOf('|') >= 0 && /^\|?.+\|.+\|?$/.test(t);
    }
    function renderMarkdown(s) {
      var blocks = [];
      var h = escapeHtml(stripThink(s));
      h = h.replace(/```([\s\S]*?)```/g, function(m, code) {
        blocks.push(code.replace(/^\n/,'').replace(/\n$/,''));
        return '§BLOCK' + (blocks.length - 1) + '§';
      });
      var out = [];
      var para = [];     // 普通文本行暂存，合并为段落（内部 <br> 换行）
      var list = null;   // 'ul' / 'ol'
      var quote = null;  // 引用行暂存
      function flushPara() { if (para.length) { out.push(para.join('<br>')); para = []; } }
      function closeList() { if (list) { out.push('</' + list + '>'); list = null; } }
      function closeQuote() { if (quote) { out.push('<blockquote>' + quote.join('<br>') + '</blockquote>'); quote = null; } }
      function closeAll() { flushPara(); closeList(); closeQuote(); }
      var lines = h.split('\n');
      for (var i = 0; i < lines.length; i++) {
        var line = lines[i];
        if (/^\s*$/.test(line)) { closeAll(); out.push('<br>'); continue; }
        // 表格：表头行 + 分隔行（| --- | --- |）
        if (isTableRow(line) && i + 1 < lines.length && isTableSep(lines[i + 1])) {
          closeAll();
          var headers = splitTableRow(line);
          i += 2; // 跳过表头与分隔行
          out.push('<table><thead><tr>');
          for (var hi = 0; hi < headers.length; hi++) out.push('<th>' + renderInline(headers[hi]) + '</th>');
          out.push('</tr></thead><tbody>');
          while (i < lines.length && isTableRow(lines[i]) && !isTableSep(lines[i])) {
            var cells = splitTableRow(lines[i]);
            out.push('<tr>');
            for (var ci = 0; ci < headers.length; ci++) {
              out.push('<td>' + renderInline(cells[ci] || '') + '</td>');
            }
            out.push('</tr>');
            i++;
          }
          out.push('</tbody></table>');
          i--; // for 循环自身还会 +1
          continue;
        }
        // 标题：# ~ ######
        var hm = line.match(/^(#{1,6})\s+(.*)$/);
        if (hm) { closeAll(); var lv = hm[1].length;
          out.push('<h' + lv + '>' + renderInline(hm[2]) + '</h' + lv + '>'); continue; }
        // 独占一行的代码块占位符
        if (/^§BLOCK\d+§$/.test(line.trim())) { closeAll(); out.push(line.trim()); continue; }
        // 引用：> 开头（escapeHtml 后 > 变 &gt;）
        var qm = line.match(/^&gt;\s?(.*)$/);
        if (qm) { flushPara(); closeList();
          if (!quote) quote = [];
          quote.push(renderInline(qm[1])); continue; }
        // 无序列表：- * + 开头
        var um = line.match(/^[-*+]\s+(.+)$/);
        if (um) { flushPara(); closeQuote();
          if (list !== 'ul') { closeList(); out.push('<ul>'); list = 'ul'; }
          out.push('<li>' + renderInline(um[1]) + '</li>'); continue; }
        // 有序列表：1. 2. …
        var om = line.match(/^\d+\.\s+(.+)$/);
        if (om) { flushPara(); closeQuote();
          if (list !== 'ol') { closeList(); out.push('<ol>'); list = 'ol'; }
          out.push('<li>' + renderInline(om[1]) + '</li>'); continue; }
        // 普通文本行
        closeList(); closeQuote();
        para.push(renderInline(line));
      }
      closeAll();
      var html = out.join('');
      html = html.replace(/§BLOCK(\d+)§/g, function(m, idx) {
        return '<pre><code>' + blocks[Number(idx)] + '</code></pre>';
      });
      return html;
    }

    // WKWebView 在 innerHTML 变更后布局要到下一帧才生效，同步滚动会按旧高度被截短，
    // 导致最后一段文字永远留在可视区外。改为 rAF 延后滚动，并连滚两帧兜底。
    function scrollBottom() {
      requestAnimationFrame(function() {
        var el = document.scrollingElement || document.documentElement;
        el.scrollTop = el.scrollHeight;
        requestAnimationFrame(function() { el.scrollTop = el.scrollHeight; });
      });
    }

    // ===== 右侧对话进度导航 =====
    // 只以用户发出的消息为基准：一条提问 = 一个圆点（AI 回复不单独占点）。
    // 悬浮提示：20 字以内显示原文，超过按字符截断加省略号（Array.from 防拆坏中文/emoji）
    function showNavTip(d) {
      var raw = String(d.getAttribute('data-raw') || '').replace(/^\s+|\s+$/g, '');
      var chars = Array.from(raw);
      navTip.textContent = chars.length > 20 ? chars.slice(0, 20).join('') + '…' : raw;
      navTip.classList.add('show');
      // 浮层放圆点左侧；用 rAF 等 opacity 生效后再量宽度定位
      requestAnimationFrame(function() {
        var r = d.getBoundingClientRect();
        var w = navTip.offsetWidth || 80;
        var x = r.left - w - 8;
        navTip.style.left = (x < 4 ? r.right + 8 : x) + 'px';
        navTip.style.top = (r.top + r.height / 2 - (navTip.offsetHeight || 22) / 2) + 'px';
      });
    }
    function hideNavTip() { navTip.classList.remove('show'); }

    // 箭头显隐：仅在圆点列溢出时显示，且到顶/到底时隐藏对应方向
    function updateNavArrows() {
      var max = dotsBox.scrollHeight - dotsBox.clientHeight;
      navUp.classList.toggle('hidden', max <= 2 || dotsBox.scrollTop <= 2);
      navDown.classList.toggle('hidden', max <= 2 || dotsBox.scrollTop >= max - 2);
    }

    // 圆点数量仅在用户消息数变化时重建，流式打字不重建
    function syncNav() {
      var msgs = messagesEl.querySelectorAll('.msg.user');
      var dots = dotsInner.querySelectorAll('.navdot');
      if (dots.length !== msgs.length) {
        dotsInner.innerHTML = '';
        for (var i = 0; i < msgs.length; i++) {
          (function(idx) {
            var d = document.createElement('button');
            d.className = 'navdot user';
            // 用气泡的原始 Markdown，避免把「复制」按钮文字也算进提示
            var b = msgs[idx].querySelector('.bubble');
            d.setAttribute('data-raw', (b && b.dataset.raw) || '');
            d.title = '跳到第 ' + (idx + 1) + ' 条提问';
            d.addEventListener('click', function() { jumpTo(idx); });
            d.addEventListener('mouseenter', function() { showNavTip(d); });
            d.addEventListener('mouseleave', hideNavTip);
            dotsInner.appendChild(d);
          })(i);
        }
      }
      updateActiveDot();
      updateNavArrows();
    }

    function jumpTo(i) {
      var msgs = messagesEl.querySelectorAll('.msg.user');
      if (i < 0 || i >= msgs.length) return;
      msgs[i].scrollIntoView({ behavior:'smooth', block:'start' });
      setActiveDot(i);
    }

    function setActiveDot(i) {
      var dots = dotsInner.querySelectorAll('.navdot');
      for (var j = 0; j < dots.length; j++) dots[j].classList.toggle('active', j === i);
      // 圆点过多时把高亮点滚进导航可视区
      var d = dots[i];
      if (d) {
        var top = d.offsetTop, bot = top + d.offsetHeight;
        if (top < dotsBox.scrollTop) dotsBox.scrollTop = top - 4;
        else if (bot > dotsBox.scrollTop + dotsBox.clientHeight)
          dotsBox.scrollTop = bot - dotsBox.clientHeight + 4;
        updateNavArrows();
      }
    }

    // 判定当前所在轮次：以视口顶部下方 48px 为探针线，取最近的一条用户消息；
    // 触底时直接选最后一条（与圆点的用户消息索引保持一致）
    function updateActiveDot() {
      var msgs = messagesEl.querySelectorAll('.msg.user');
      if (!msgs.length) return;
      var el = document.scrollingElement || document.documentElement;
      var max = el.scrollHeight - el.clientHeight;
      if (max - el.scrollTop < 24) { setActiveDot(msgs.length - 1); return; }
      var probe = el.scrollTop + 48, idx = 0;
      for (var i = 0; i < msgs.length; i++) {
        if (msgs[i].offsetTop <= probe) idx = i; else break;
      }
      setActiveDot(idx);
    }

    function addMessage(role, text, deferNav, attachmentsJson) {
      var row = document.createElement('div');
      row.className = 'msg ' + role;
      // 所有消息统一纵向容器：附件/思考区在上、正文在下；用户消息右对齐
      var stack = document.createElement('div');
      stack.className = 'msg-stack';
      // 附件：图片渲染缩略图，文件渲染 chip（数据来自原生，图片为 data URL）
      var atts = [];
      try { atts = attachmentsJson ? JSON.parse(attachmentsJson) : []; } catch (e) { atts = []; }
      if (atts.length) {
        var box = document.createElement('div');
        box.className = 'attach-box';
        atts.forEach(function(a) {
          if (a && a.kind === 'image' && a.data) {
            var img = document.createElement('img');
            img.className = 'attach-img';
            img.src = a.data;
            img.alt = a.fileName || '';
            box.appendChild(img);
          } else if (a) {
            var chip = document.createElement('div');
            chip.className = 'attach-chip';
            chip.textContent = '📄 ' + (a.fileName || '文件');
            box.appendChild(chip);
          }
        });
        stack.appendChild(box);
      }
      var bubble = document.createElement('div');
      bubble.className = 'bubble';
      bubble.innerHTML = renderMarkdown(text);
      bubble.dataset.raw = text;          // 复制按钮用：保存原始 Markdown
      addCopyButton(bubble);
      stack.appendChild(bubble);
      row.appendChild(stack);
      messagesEl.appendChild(row);
      if (!deferNav) syncNav();
      scrollBottom();
      return bubble;
    }

    function appendUserMessage(text, attachmentsJson) { addMessage('user', text, false, attachmentsJson); }

    function loadHistory(json) {
      messagesEl.innerHTML = '';
      currentBubble = null; currentRaw = ''; typeQueue = []; pumping = false;
      inlineThinking = false; pendingTag = '';
      stableLen = 0; lastPaintAt = 0; blocksEl = null; liveEl = null; paintedAny = false;
      var arr = [];
      try { arr = JSON.parse(json); } catch (e) {}
      arr.forEach(function(m) {
        if (m && m.content != null) addMessage(m.role, m.content, true, m.attachments || null);
      });
      syncNav();   // 批量加载后一次性重建圆点
      scrollBottom();
    }

    function beginAI() {
      currentRaw = '';
      typeQueue = [];
      inlineThinking = false; pendingTag = '';
      stableLen = 0; lastPaintAt = 0; blocksEl = null; liveEl = null; paintedAny = false; thinkingEl = null;
      showRetry(false); showRegen(false); showEdit(false);
      currentBubble = addMessage('assistant', '', true);
      currentBubble.classList.add('cursor');
    }

    // 思考过程区：灰色小字，位于正文气泡上方（同一纵向容器内）；只在收到 thinking 时出现。
    // 默认折叠，点击标题展开/收起
    function ensureThinking() {
      if (thinkingEl) return thinkingEl;
      thinkingEl = document.createElement('div');
      thinkingEl.className = 'thinking-box collapsed';
      thinkingEl.innerHTML = '<div class="thinking-head"><span class="thinking-chev">▾</span><span class="tlabel">💭 思考中…</span></div><div class="thinking-body"></div>';
      currentBubble.parentNode.insertBefore(thinkingEl, currentBubble);
      return thinkingEl;
    }

    // 思考框折叠切换：事件委托，动态创建的框也能响应点击
    document.addEventListener('click', function(e) {
      var h = e.target.closest ? e.target.closest('.thinking-head') : null;
      if (!h) return;
      h.parentElement.classList.toggle('collapsed');
      scrollBottom();
    });

    // 正文增量渲染：空行是 Markdown 的天然段落边界，之前的段落渲染一次就不再重渲；
    // 最后一段（可能还在打字/未闭合代码块）每次只重渲自己，避免长回复整段 O(n²)。
    // 代码围栏未闭合时不切段，等闭合后一次性渲染，防止半截代码被拆成两段。
    function ensureBlockEls() {
      if (!blocksEl) {
        blocksEl = document.createElement('div');
        blocksEl.className = 'mdBlocks';
        currentBubble.appendChild(blocksEl);
      }
      if (!liveEl) {
        liveEl = document.createElement('div');
        liveEl.className = 'mdLive';
        currentBubble.appendChild(liveEl);
      }
    }

    // 找到最后一个可安全切段的空行（代码围栏外）；围栏未闭合时返回起点
    function stableCut(raw, from) {
      var cut = from;
      var fence = false;
      var i = from;
      while (i < raw.length) {
        var nl = raw.indexOf('\n', i);
        if (nl < 0) break;          // 最后一行还没结束，留作"当前段"
        var line = raw.slice(i, nl);
        i = nl + 1;
        if (/^\s*(```|~~~)/.test(line)) {
          if (!fence) {
            fence = true;
          } else {
            fence = false;
            cut = i;                // 代码块闭合：整块可以切出去
          }
          continue;
        }
        if (fence) continue;
        if (/^\s*$/.test(line)) cut = i;   // 空行：段落结束
      }
      return fence ? from : cut;
    }

    function pumpPaint() {
      if (!currentBubble) return;
      ensureBlockEls();
      var now = Date.now();
      var pending = currentRaw.length - stableLen;
      // 40ms 节流；积压过多时立即重渲，避免长时间停在旧画面
      if (lastPaintAt && now - lastPaintAt < 40 && pending < 4000) return;
      lastPaintAt = now;

      var cut = stableCut(currentRaw, stableLen);
      if (cut > stableLen) {
        var seg = currentRaw.slice(stableLen, cut);
        var leadingBlank = !paintedAny && /^\s*$/.test(seg);   // 开头空行与整段渲染一致地丢弃
        var html = leadingBlank ? '' : renderMarkdown(seg);
        if (html === '<br>') html = '';   // 纯空行段统一在下面补一个分隔
        if (!leadingBlank && /(^|\n)[ \t]*\n$/.test(seg)) html += '<br>';
        if (html) {
          blocksEl.insertAdjacentHTML('beforeend', html);
          paintedAny = true;
        }
        stableLen = cut;
      }
      // 当前段整体重渲：只包含最后一个空行之后的内容，长度有限
      liveEl.innerHTML = renderMarkdown(currentRaw.slice(stableLen));
      scrollBottom();
    }

    // 内联 <think> 状态：有些模型即使关闭 think 仍把推理塞进 content，
    // 入队时就拆出来，避免思考融进正文
    var inlineThinking = false;
    var pendingTag = '';   // 流式分块可能把 <think> 标签本身劈开（如 <thi|nk>），扣住尾部前缀等拼齐

    // s 的尾部是否是 tag 的未完成前缀（如 '<thi' 是 '<think>' 的前缀），返回前缀长度
    function tailTagPrefixLen(s, tag) {
      var max = Math.min(s.length, tag.length - 1);
      for (var L = max; L >= 1; L--) {
        if (s.slice(s.length - L) === tag.slice(0, L)) return L;
      }
      return 0;
    }

    // 把一段 content 按 <think>...</think> 切成 thinking/content 片段（标签可跨 chunk 劈开）
    function splitInlineThink(text) {
      var parts = [], rest = pendingTag + String(text);
      pendingTag = '';
      while (rest.length > 0) {
        if (inlineThinking) {
          var end = rest.indexOf('</think>');
          if (end < 0) {
            // 尾部可能是被劈开的 </think> 前缀：扣住，其余进思考区
            var hold = tailTagPrefixLen(rest, '</think>');
            if (hold > 0) {
              if (rest.length > hold) parts.push({ text: rest.slice(0, rest.length - hold), kind: 'thinking' });
              pendingTag = rest.slice(rest.length - hold);
            } else {
              parts.push({ text: rest, kind: 'thinking' });
            }
            break;
          }
          if (end > 0) parts.push({ text: rest.slice(0, end), kind: 'thinking' });
          rest = rest.slice(end + 8);
          inlineThinking = false; pendingTag = '';
        } else {
          var start = rest.indexOf('<think>');
          if (start < 0) {
            var hold2 = tailTagPrefixLen(rest, '<think>');
            if (hold2 > 0) {
              if (rest.length > hold2) parts.push({ text: rest.slice(0, rest.length - hold2), kind: 'content' });
              pendingTag = rest.slice(rest.length - hold2);
            } else {
              parts.push({ text: rest, kind: 'content' });
            }
            break;
          }
          if (start > 0) parts.push({ text: rest.slice(0, start), kind: 'content' });
          rest = rest.slice(start + 7);
          inlineThinking = true;
        }
      }
      return parts;
    }

    // chunk 入队，按帧逐字吐出。kind="thinking" 写思考区，kind="content" 写正文气泡
    function queueChunk(chunk, kind) {
      if (!currentBubble) beginAI();
      if ((kind || 'content') === 'content') {
        // content 里若混着内联 <think>，拆成两段分别入队（思考不再污染正文）
        splitInlineThink(chunk).forEach(function(part) {
          if (part.text.length > 0) typeQueue.push(part);
        });
      } else {
        typeQueue.push({ text: chunk, kind: kind });
      }
      pump();
    }

    // 批量入队（原生侧按 40ms 合并 chunk，减少 evaluateJavaScript 次数）
    function queueChunks(items) {
      if (!Array.isArray(items)) return;
      for (var i = 0; i < items.length; i++) {
        var it = items[i];
        if (it && it.length >= 2) queueChunk(String(it[0]), it[1]);
      }
    }

    function pump() {
      if (pumping) return;
      pumping = true;
      var drain = function() {
        if (typeQueue.length === 0) { pumping = false; return; }
        var item = typeQueue.shift();
        var chars = Array.from(item.text);
        var i = 0;
        var frame = function() {
          if (i < chars.length) {
            // 队列积压时加大每帧输出量，避免长回复"永远打不完"
            var batch = typeQueue.length > 40 ? 24
                      : typeQueue.length > 12 ? 12
                      : typeQueue.length > 4 ? 8 : 4;
            var n = 0;
            while (i < chars.length && n < batch) {
              var ch = chars[i++];
              if (item.kind === 'thinking') {
                ensureThinking().querySelector('.thinking-body').textContent += ch;
              } else {
                currentRaw += ch;
                pumpPaint();
              }
              n++;
            }
            requestAnimationFrame(frame);
          } else {
            drain();
          }
        };
        frame();
      };
      drain();
    }

    function endAI() {
      var wait = function() {
        // 流结束时可能还扣着半截未闭合的标签前缀，按当前状态补吐出去
        if (pendingTag) {
          typeQueue.push({ text: pendingTag, kind: inlineThinking ? 'thinking' : 'content' });
          pendingTag = '';
          pump();   // 补推必须触发泵，否则字符永远留在队列里
        }
        if (pumping || typeQueue.length > 0) { setTimeout(wait, 40); return; }
        if (currentBubble) {
          currentBubble.innerHTML = renderMarkdown(currentRaw);
          currentBubble.dataset.raw = currentRaw;
          addCopyButton(currentBubble);
          currentBubble.classList.remove('cursor');
        }
        if (thinkingEl) {
          var lab = thinkingEl.querySelector('.tlabel');
          if (lab) lab.textContent = '💭 思考';   // 收工后标题不再闪"中…"（只改文字，保留箭头）
        }
        currentBubble = null;
        inlineThinking = false; pendingTag = '';
        stableLen = 0; lastPaintAt = 0; blocksEl = null; liveEl = null; paintedAny = false; thinkingEl = null;
        scrollBottom();
      };
      wait();
    }

    // 中断（停止/超时）且没有任何内容时，把空气泡撤掉，界面不留尾巴
    function discardEmptyBubble() {
      if (thinkingEl) thinkingEl.remove();
      // 无内容时删掉整个 stack（含气泡），不留空壳消息行
      if (currentBubble && !currentRaw) {
        var stack = currentBubble.parentNode;
        if (stack) stack.remove(); else currentBubble.remove();
      }
      currentBubble = null; currentRaw = ''; typeQueue = []; pumping = false;
      inlineThinking = false; pendingTag = '';
      stableLen = 0; lastPaintAt = 0; blocksEl = null; liveEl = null; paintedAny = false; thinkingEl = null;
      syncNav();
    }

    function setAIError(msg) {
      if (!currentBubble) beginAI();
      currentBubble.classList.remove('cursor');
      currentBubble.innerHTML = '<span style="color:#ff9f0a">❌ ' + escapeHtml(msg) + '</span>';
      currentBubble = null;
      typeQueue = [];
      pumping = false;
      inlineThinking = false; pendingTag = '';
      stableLen = 0; lastPaintAt = 0; blocksEl = null; liveEl = null; paintedAny = false; thinkingEl = null;
    }

    function setStatus(t) { statusEl.textContent = t || ''; }

    // 「↺ 重试」：出错/超时/停止后由原生侧调 showRetry(true) 显示；
    // 点击经由 webkit 消息桥回到原生重发最后一轮
    var retryBtn = document.getElementById('retryBtn');
    var regenBtn = document.getElementById('regenBtn');
    var editBtn = document.getElementById('editBtn');
    function showRetry(v) { retryBtn.classList.toggle('show', !!v); }
    function showRegen(v) { regenBtn.classList.toggle('show', !!v); }
    function showEdit(v) { editBtn.classList.toggle('show', !!v); }
    retryBtn.addEventListener('click', function() {
      window.webkit && window.webkit.messageHandlers &&
        window.webkit.messageHandlers.retry && window.webkit.messageHandlers.retry.postMessage(1);
    });
    regenBtn.addEventListener('click', function() {
      window.webkit && window.webkit.messageHandlers &&
        window.webkit.messageHandlers.regenerate && window.webkit.messageHandlers.regenerate.postMessage(1);
    });
    editBtn.addEventListener('click', function() {
      window.webkit && window.webkit.messageHandlers &&
        window.webkit.messageHandlers.editLast && window.webkit.messageHandlers.editLast.postMessage(1);
    });

    // 气泡复制：悬停出现「复制」，把原始 Markdown 文本写入剪贴板
    function addCopyButton(bubble) {
      if (bubble.querySelector('.copyBtn')) return;   // 已有则不重复加
      var btn = document.createElement('button');
      btn.className = 'copyBtn';
      btn.textContent = '复制';
      btn.title = '复制这条消息的原始 Markdown 文本';
      btn.addEventListener('click', function(e) {
        e.stopPropagation();
        var text = bubble.dataset.raw || '';
        var done = function() {
          btn.textContent = '✓ 已复制';
          setTimeout(function() { btn.textContent = '复制'; }, 1200);
        };
        if (navigator.clipboard && navigator.clipboard.writeText) {
          navigator.clipboard.writeText(text).then(done, done);
        } else {
          // 兜底：部分 WKWebView 场景下 clipboard API 不可用（非安全源）
          var ta = document.createElement('textarea');
          ta.value = text;
          ta.style.position = 'fixed';
          ta.style.opacity = '0';
          document.body.appendChild(ta);
          ta.select();
          try { document.execCommand('copy'); done(); } catch (err) {}
          document.body.removeChild(ta);
        }
      });
      bubble.appendChild(btn);
    }

    function clearChat() {
      messagesEl.innerHTML = '';
      currentBubble = null; currentRaw = ''; typeQueue = []; pumping = false;
      inlineThinking = false; pendingTag = '';
      setStatus('');
      showRetry(false); showRegen(false); showEdit(false);
      syncNav();
    }

    // 用户手动滚动时更新高亮（rAF 节流，避免滚动事件里反复布局）
    var scrollTicking = false;
    window.addEventListener('scroll', function() {
      hideNavTip();   // 滚动时提示跟随的圆点已变，先隐藏
      if (scrollTicking) return;
      scrollTicking = true;
      requestAnimationFrame(function() { scrollTicking = false; updateActiveDot(); });
    }, { passive:true });
    document.getElementById('toBottom').addEventListener('click', function() { scrollBottom(); });
    // 导航列自身滚动：更新箭头显隐 + 隐藏悬浮提示
    dotsBox.addEventListener('scroll', function() { hideNavTip(); updateNavArrows(); }, { passive:true });
    // 点箭头翻页（一次约一屏的一半 = 7 个点 × 17px ≈ 120px）
    navUp.addEventListener('click', function() { dotsBox.scrollTop -= 120; });
    navDown.addEventListener('click', function() { dotsBox.scrollTop += 120; });
    </script>
    </body>
    </html>
    """#
}
