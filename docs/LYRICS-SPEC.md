# 歌词数据规范

版本 1.0 · 2026-12-18

本文规定本项目使用的歌词文件格式、时间语义、对唱与背景歌词标记、翻译和读音标记，以及播放器应如何处理重叠歌词。目标是让歌词数据能够稳定驱动逐行、逐词和长音显示。

本文分成两层。

- **制作规范**规定新歌词文件应如何编写。
- **当前实现**说明 `PlaybackLyricsDocument` 能解析什么。实现支持范围比完整 LRC、TTML 标准小，不能解析的特性不得作为本项目歌词的必需依赖。

## 1. 数据选择与文件优先级

播放器按以下顺序寻找歌词。

1. 音频同名的 `*.word.ttml`
2. 音频同名的 `*.ttml`
3. 音频同名的 `*.lrc`
4. 去掉音频扩展名后的同名文件（最多 8 MiB，支持同步歌词或含正文的 TTML）
5. 缓存歌词
6. 音频容器内的歌词标签
7. 通过 ffprobe 读取的 `lyrics`、`unsyncedlyrics` 或 `syncedlyrics` 标签

第 4 步之后，若文件名以半角或全角括号版本名结尾，还会去掉末尾一组括号，再按 1–3 的顺序查找。例如 `34 - Shake It Off (Live).m4a` 可匹配 `34 - Shake It Off.ttml`。现场版与录音室版时间不同，建议保留完整版本名。

本地同名 sidecar 优先于缓存和音频内嵌歌词。TTML 文件必须包含 `<tt>` 根元素。LRC 文件使用 UTF-8，带 BOM 的 UTF-8 和带 BOM 的 UTF-16 文件也可被读取。

同一首歌只应维护一个权威歌词来源。若同时提供 TTML 和 LRC，TTML 应包含完整逐词信息，LRC 只作为降级版本。

## 2. 共同时间规则

### 2.1 时间单位

TTML 的时间使用秒、`mm:ss` 或 `hh:mm:ss`。

```text
1.250s
00:01.250
00:00:01.250
```

统一使用小数点并保留三位小数。带冒号的时间也接受逗号。TTML 裸数字按秒处理，子元素的 begin 从音轨零点计算，不累加父级时间。当前实现只接受非负绝对时间，不依赖帧、tick、相对容器时间或复杂时钟表达式。

LRC 的时间使用 `mm:ss.xx`、`mm:ss.xxx` 或 `hh:mm:ss.xxx`。

### 2.2 开始和结束

每一条歌词都有开始时间。结束时间用于逐词高亮、背景歌词回收、重叠歌词保留和间奏判断。

- TTML 应尽量给每个演唱 span 写 `begin` 和 `end`。
- `dur` 等于从 `begin` 开始的持续时间。
- 段落 `end` 是整句的保底结束时间。
- 没有结束时间时，播放器只能按开始时间显示，不能可靠推断长音结束。
- 下一句开始时间不能被当成长音结束时间。

同一句中允许重叠。重叠表示两个声音同时存在，不能通过排序或裁剪消除。

### 2.3 重叠行的显示原则

下一句开始时，上一句仍在演唱，播放器应同时保留两行的布局空间。上一行根据自身最后一个词或显式 `end` 结束，下一行按自己的 `begin` 进入。背景歌词也遵循自己的结束时间，不能因为主唱换行而立即被挤走。

## 3. LRC 规范

LRC 适合逐行同步，不能表达可靠的逐词结束时间。需要逐词动画、背景人声、对唱方向或长音数据时，应使用 TTML。

### 3.1 基本行

```lrc
[00:12.340]The tide is turning
[00:16.890]Lights on the pier
```

一个时间标签对应一行歌词。时间标签前后的空白会被忽略。

### 3.2 同行多个时间标签

同一歌词在多个位置重复出现时，可写多个时间标签。

```lrc
[00:12.340][01:42.120]The same refrain
```

解析器会生成两个时间点。相同时间点的不同文本会合并为同一 cue，并以换行分隔。

### 3.3 offset

```lrc
[offset:-250]
[00:10.000]歌词
```

`offset` 的单位是毫秒。当前实现从每个时间标签减去 offset，因此 `-250` 会使歌词相对音频延后 250 ms，`+250` 会使歌词提前 250 ms。制作时应先校准音频和歌词的实际起唱点，再使用 offset。不要同时修改大量时间和 offset。

### 3.4 元数据

以下元数据会被忽略，不会生成歌词行。

```lrc
[ar:Artist]
[ti:Title]
[al:Album]
[au:Writer]
[by:Editor]
[re:Tool]
[ve:1.0]
[length:03:45]
[id:123]
[tool:lyrics-tool]
[language:en]
```

元数据应放在文件顶部。未知的方括号内容不应混入正式歌词，除非确认当前解析器会忽略它。

### 3.5 未定时后续行

时间标签之后的未定时文本会附加到最近一组带时间标签的行，并以换行显示。

```lrc
[00:20.000]主唱歌词
背景回应
```

这种写法只能表示静态的第二行，不能表示背景回应的独立进入、逐词高亮或结束时间。制作背景歌词应使用 TTML。

### 3.6 Enhanced LRC 的限制

当前实现会移除行内时间标签，不把它们用于逐词动画。

```lrc
[00:20.000]<00:20.000>We <00:20.450>were <00:20.800>young
```

播放器会显示 `We were young`，但逐词时序不会从这些标签建立。需要逐词数据时请转换为 TTML。

### 3.7 LRC 的制作禁忌

- 不要依靠相邻两行起始时间推断长音。
- 空时间标签只标记真实停唱点，不能给单个词设置结束时间。
- 不要把背景歌词写进主唱文本后再期待播放器自动拆分。
- 不要用括号替代明确的背景角色标记，只有 TTML 解析器会拆分括号。
- 不要在同一时间点放多个版本的翻译和原文，除非确实需要合并换行。

## 4. TTML 规范

TTML 是本项目的推荐格式。它可以表达逐词时间、重叠演唱、背景歌词、对唱、翻译和读音。

### 4.1 最小文件结构

```xml
<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    itunes:timing="Word">
  <body>
    <div>
      <p begin="12.340" end="16.890">
        <span begin="12.340" end="13.100">We</span>
        <span begin="13.100" end="14.000">were</span>
        <span begin="14.000" end="16.890">young</span>
      </p>
    </div>
  </body>
</tt>
```

### 4.2 段落 `p`

`p` 表示一条可独立进入的歌词行。

- `begin` 是该行的显示和演唱起点。
- `end` 是该行的保底结束时间。
- `dur` 可以代替 `end`。
- 若 `p` 没有 `begin`，当前实现把它视为未定时文本并放入 `plainLines`，不会创建同步 cue。
- `p` 中的 XML 缩进会折叠为空格。
- `<br/>` 表示强制换行，适合同一时间点的两段歌词或原文中的明确换行。

推荐始终给带演唱内容的 `p` 写 `begin` 和 `end`，并保证 `p` 的 `end` 不早于其最后一个子 span 的 `end`。

### 4.3 逐词 span

每一个有声音的片段使用带时间的 `span`。

```xml
<p begin="20.000" end="23.500">
  <span begin="20.000" end="20.420">I</span>
  <span begin="20.420" end="21.100">remember</span>
  <span begin="21.100" end="23.500">it</span>
</p>
```

同一单词被拆成多个音节时，可以连续使用多个 span。显示层应把相邻片段视作一个连续词形，不应在每个音节之间制造明显跳动。

```xml
<p begin="30.000" end="33.000"><span begin="30.000" end="30.320">ea</span><span begin="30.320" end="33.000">sy</span></p>
```

词内及连续汉字之间不要插入缩进或换行，否则会多出空格。英文词间显式留一个空格。无时间的嵌套 span 继承外层时间。定时 span 缺起点时继承父起点，终点依次取 end、起点加 dur、父终点。不要同时写 end 和 dur。注释角色的整棵子树不会混入主唱文字。

### 4.4 长音数据

长音必须由真实的逐词或逐音节结束时间表达。

```xml
<p begin="40.000" end="44.800">
  <span begin="40.000" end="44.800">stay</span>
</p>
```

当前播放器以连续实际演唱时长判断长音。有效累计时长达到 2 秒才启用长音效果。相邻音节的重叠时间只计一次，音节之间的空白不计入。这个 2 秒是本项目的显示参数，仍应提供准确时间，不能只拉长 span 以强行触发效果。

### 4.5 背景歌词 `x-bg`

背景歌词使用 `ttm:role="x-bg"`。它可以独立存在，也可以嵌套在主唱段落内。

```xml
<p begin="50.000" end="54.000">
  <span begin="50.000" end="52.000">I know</span>
  <span ttm:role="x-bg">
    <span begin="51.000" end="53.500">oh</span>
  </span>
</p>
```

推荐不把括号作为数据的一部分。播放器会把 `x-bg` 放在次级歌词行，并按背景 span 的结束时间回收。背景歌词在下一句开始后仍在演唱时，必须继续保留布局空间。

#### 先唱的小歌词放在哪一行

先按乐句归属选择父段落，再按实际起唱时间排上下位置。假设 “ba ba” 引出下一句 “Run”，即使上一句还在唱，也把它放进 “Run” 所在的 p，写在主唱之前。

```xml
<p begin="54.000" end="56.800">Wait</p>
<p begin="56.000" end="59.000">
  <span ttm:role="x-bg" begin="56.000" end="57.200">ba ba<span ttm:role="x-translation">吧吧</span></span>
  <span begin="57.000" end="59.000">Run</span>
</p>
```

当前解析器要求首个定时片段是伴唱、伴唱起点严格早于主唱、主唱也有定时片段且末尾没有伴唱。满足时拆出上方独立小行，主行从 57 秒开始，伴唱译文随小行。56–56.8 秒保留上一句，57–57.2 秒保留小行与新主唱。相同起点不会触发此拆分。一个 p 只汇总一组背景文本，前后都有回应时建议分段。

背景歌词也可以单独作为一个段落。独立 p 没有指向某个主唱 p 的归属标记，播放器按时间排序，不按最近主句猜归属。

```xml
<p begin="60.000" end="62.000">
  <span ttm:role="x-bg">
    <span begin="60.000" end="62.000">come on</span>
  </span>
</p>
```

没有 `x-bg` 的成对 `()` 或 `（）` 会被当前实现作为兼容背景歌词处理。这个行为用于旧数据兼容，新文件仍应使用 `x-bg`。

### 4.6 对唱与说话人

在 metadata 中声明人物 agent，并在 `p` 上使用 `ttm:agent`。

```xml
<head>
  <metadata>
    <ttm:agent type="person" xml:id="v1"/>
    <ttm:agent type="person" xml:id="v2"/>
    <ttm:agent type="group" xml:id="all"/>
  </metadata>
</head>
<body>
  <div>
    <p begin="70.000" end="72.000" ttm:agent="v1">First line</p>
    <p begin="71.000" end="73.000" ttm:agent="v2">Answer line</p>
    <p begin="74.000" end="76.000" ttm:agent="all">Together</p>
  </div>
</body>
```

当前实现的排版规则如下。

- 不同 person agent 交接时切换左右位置。
- 同一个 agent 连续演唱时保持原侧。
- group agent 不触发左右切换。
- 只有背景人声的行继承该 agent 上次独唱位置。
- 重叠段落按各自的开始和结束时间同时保留。

### 4.7 翻译 `x-translation`

翻译使用 `ttm:role="x-translation"`。翻译是注释，不计入主唱逐词时间。

```xml
<p begin="80.000" end="82.000" itunes:key="L80">
  <span begin="80.000" end="82.000">Stay with me</span>
  <span ttm:role="x-translation">陪着我</span>
</p>
```

若使用 Apple 风格的集中注释表，使用 `itunes:key` 关联。

```xml
<metadata>
  <itunes:translations>
    <itunes:text for="L80">陪着我</itunes:text>
  </itunes:translations>
</metadata>
```

集中读音表对应 `itunes:transliterations`，同样用 `itunes:text for` 匹配唯一的段落 key。每类注释优先取行内非空内容，集中表同键取首条有效记录，不按语言自动选取。与原文相同的注释会被过滤。

翻译中可以使用 `<br/>`。背景翻译应放在 `x-bg` 子树内，不能把背景翻译写成主翻译，否则会占用主唱位置。

### 4.8 读音 `x-roman`

读音使用 `ttm:role="x-roman"`。它不参与主唱文字和主唱时间。

```xml
<p begin="90.000" end="93.000" itunes:key="L90">
  <span begin="90.000" end="93.000">목소릴</span>
  <span ttm:role="x-roman">
    <span begin="90.000" end="91.300">mok so ril</span>
  </span>
</p>
```

当前实现会对部分韩文读音执行拉丁化转换，因此数据应优先提供最终希望显示的拉丁字母。带时间的读音 span 会支持逐词读音高亮。

### 4.9 组合示例

下面的例子展示主唱、背景人声、翻译和重叠下一句。

```xml
<p begin="100.000" end="103.200" itunes:key="L100" ttm:agent="v1">
  <span begin="100.000" end="100.600">Hold</span>
  <span begin="100.600" end="101.200">me</span>
  <span ttm:role="x-bg">
    <span begin="101.000" end="103.200">hold me</span>
  </span>
  <span ttm:role="x-translation">抱紧我</span>

</p>
<p begin="102.500" end="105.000" ttm:agent="v2">
  <span begin="102.500" end="103.100">I</span>
  <span begin="103.100" end="105.000">know</span>
</p>
```

这表示 102.500 秒时第二位歌手进入，但第一句的背景声仍持续到 103.200 秒。显示层不应在 102.500 秒直接删除第一句的背景行。

## 5. 换行、间奏和空白

### 5.1 同一行强制换行

同一段歌词需要在视觉上拆成两行时使用 `<br/>`。

```xml
<p begin="110.000" end="114.000">
  <span begin="110.000" end="112.000">First part</span>
  <br/>
  <span begin="112.000" end="114.000">Second part</span>
</p>
```

不要使用源码换行代替 `<br/>`。源码换行会被折叠为空格。

### 5.2 歌词之间的空白

空白不应通过虚假的歌词文本表示。长间奏需要下一句和前一句的真实结束时间。当前实现只有在明确结束点或 LRC 的显式空时间戳存在，并且间隔至少 5 秒时，才创建间奏占位。

```lrc
[00:10.000]上一句
[00:12.500]
[00:20.000]下一句
```

TTML 推荐写明确的 `end`。

```xml
<p begin="10.000" end="12.500"><span begin="10.000" end="12.500">上一句</span></p>
<p begin="20.000" end="22.000"><span begin="20.000" end="22.000">下一句</span></p>
```

## 6. 校验规则

发布歌词前应检查以下内容。

### 必须通过

- 所有同步 LRC 行都有合法时间标签。
- TTML XML 可以解析，根元素是 `<tt>`。
- 所有带声音的 `p` 有 `begin`。
- 所有逐词 span 的 `end` 不早于 `begin`。
- `p end` 不早于该段中最后一个声音 span 的结束时间。
- 同时演唱的声音使用重叠时间表达，而不是复制到下一行。
- 背景人声使用 `x-bg`，对唱使用 `ttm:agent`。
- 翻译和读音位于对应 annotation role 下。
- `<br/>` 只用于需要显示换行的位置。

### 应修复

- 只有起始时间、没有任何结束时间的逐词歌词。
- 通过相邻下一句时间猜长音。
- 背景歌词没有结束时间。
- 用括号包住整句但同时又标为主唱。
- 同一歌词既作为主唱文本出现，又在翻译或读音注释中重复出现。
- 同一时间点重复写相同文本。
- 使用当前实现不支持的帧、tick 或相对时间表达式。

## 7. 播放器显示约定

歌词数据只描述声音和语义，显示层负责动效。显示层应遵循这些约定。

- 行进入时间以该行 `begin` 和滚动预告窗口计算，不能把预告时间写回歌词数据。
- 行离开时间由下一行进入和当前行最后一个有效声音结束共同决定。
- 逐词填充使用 span 的真实时间比例。
- 按整词时间区间的并集预判是否达到 2 秒，符合条件时从该词起唱开始表现，无需先等 2 秒。
- 背景行按自己的声音结束时间淡出，不能因为主行换行被挤走。
- 重叠主唱和背景歌词保留独立布局空间，直到各自结束。
- seek、暂停和倒退播放必须根据同一时间线重新计算活动行。
- 开启“减少动态效果”时可以取消位移、缩放和滚动动画，但不能取消歌词同步和逐词进度。

## 8. 推荐文件模板

### 8.1 行级 LRC 模板

```lrc
[ar:Artist]
[ti:Title]
[al:Album]
[offset:0]

[00:00.000]第一行
[00:04.250]第二行
[00:08.900]第三行
```

### 8.2 逐词 TTML 模板

```xml
<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml"
    xmlns:ttm="http://www.w3.org/ns/ttml#metadata"
    xmlns:itunes="http://music.apple.com/lyric-ttml-internal"
    itunes:timing="Word">
  <head>
    <metadata>
      <ttm:agent type="person" xml:id="v1"/>
      <itunes:translations>
        <itunes:text for="L1">翻译</itunes:text>
      </itunes:translations>
    </metadata>
  </head>
  <body>
    <div>
      <p begin="0.000" end="3.000" itunes:key="L1" ttm:agent="v1">
        <span begin="0.000" end="0.500">First</span>
        <span begin="0.500" end="1.200">line</span>
        <span ttm:role="x-bg">
          <span begin="1.000" end="2.800">echo</span>
        </span>
      </p>
    </div>
  </body>
</tt>
```

## 9. 与完整标准的边界

本项目规范不是完整的 W3C TTML 实现，也不是 Apple 私有歌词格式的官方复刻。当前解析器明确支持本文件中的绝对秒数和时分秒、段落和 span、`begin`/`end`/`dur`、`<br/>`、`x-bg`、`x-translation`、`x-roman`、`ttm:agent`、`itunes:key` 和集中 annotation。完整 TTML 的布局、样式、帧率时钟、tick 时间、相对容器时间和复杂多说话人定位不属于当前数据契约。

详见[歌词动画与验证](LYRICS-ANIMATION.md)。本项目把显示参数写在播放器实现和动画文档中，歌词文件只提供可验证的时间和语义数据。
