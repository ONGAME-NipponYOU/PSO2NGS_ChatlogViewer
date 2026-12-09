Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# --- [設定項目1] ログフォルダのパス ---
# config.iniで指定がない場合は「ドキュメント\SEGA\PHANTASYSTARONLINE2\log_ngs」を使います
$logDir = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "SEGA\PHANTASYSTARONLINE2\log_ngs"

# --- [設定項目2] 外部設定ファイル(config.ini)の読み込み処理 ---
# EXEとして実行した場合はEXEの場所、.ps1として実行した場合はスクリプトの場所でconfig.iniを探します
if ($MyInvocation.MyCommand.CommandType -eq "ExternalScript") {
    $currentDir = Split-Path -Parent -Path $MyInvocation.MyCommand.Definition
} else {
    $currentDir = Split-Path -Parent -Path ([Environment]::GetCommandLineArgs()[0])
}
$configPath = Join-Path $currentDir "config.ini"

# 各種設定のデフォルト値（config.example.ini と同じ値。config.iniがなくても見やすく表示するため）
$fontType = "BIZ UDゴシック"
$fontSize = 14
$formSize_X = 1280
$formSize_Y = 720
$highlightWords = @("緊急", "募集中", "レア") # 強調ワードの初期値

# config.iniが存在する場合のみ、中身を読み取って変数を上書きします
if (Test-Path $configPath) {
    try {
        $iniContent = Get-Content $configPath -Encoding UTF8
        foreach ($line in $iniContent) {
            $trimmedLine = $line.Trim()
            # 「キー=値」の形式かつ、セクション名（[]）でない行を解析
            if ($trimmedLine -match "=" -and -not $trimmedLine.StartsWith("[")) {
                $pair = $trimmedLine.Split("=", 2)
                if ($pair.Count -eq 2) {
                    $key = $pair[0].Trim()
                    $val = $pair[1].Trim()
                    switch ($key) {
                        "LogPath"    { $logDir = $val }
                        "FontType"   { $fontType = $val }
                        "FontSize"   { $fontSize = [int]$val }
                        "FormSize_X" { $formSize_X = [int]$val }
                        "FormSize_Y" { $formSize_Y = [int]$val }
                        "Keywords"   { 
                            # カンマ区切りの文字列を分割して配列に変換
                            $script:highlightWords = $val.Split(",").ForEach({ $_.Trim().Trim('"') }) 
                        }
                    }
                }
            }
        }
    } catch { 
        # 読み込み失敗時はデフォルト設定で続行 
    }
}

# --- [UI構成] メインウィンドウとテキストエリアの作成 ---
$form = New-Object Windows.Forms.Form
$form.Text = "PSO2 NGS Log Monitor"
$form.Size = New-Object Drawing.Size($formSize_X, $formSize_Y)
$form.TopMost = $true # 常に最前面に表示

# 文字表示用のリッチテキストボックス設定
$richTextBox = New-Object Windows.Forms.RichTextBox
$richTextBox.Dock = "Fill"                   # ウィンドウ全体に広げる
$richTextBox.BackColor = [System.Drawing.Color]::FromArgb(255, 0, 10, 40)
$richTextBox.ForeColor = [Drawing.Color]::White
$richTextBox.Font = New-Object Drawing.Font($fontType, $fontSize)
# 指定したフォントがパソコンに入っていない場合は、Windows標準の等幅フォントを使う
# （見つからないフォントは Microsoft Sans Serif に置き換わり、名前の幅がそろわなくなるため）
if ($richTextBox.Font.Name -eq "Microsoft Sans Serif" -and $fontType -ne "Microsoft Sans Serif") {
    $richTextBox.Font = New-Object Drawing.Font("MS Gothic", $fontSize)
}
$richTextBox.ReadOnly = $true                 # ユーザーによる編集を禁止
$richTextBox.WordWrap = $true                 # 端で自動折り返し
$form.Controls.Add($richTextBox)

# --- [注目モード] キャラ名クリックで、そのキャラの発言を強調する ---
# 注目中のキャラはソフトを終了すると消えます（保存しません）
$keywordBackColor = [Drawing.Color]::FromArgb(255, 80, 40, 40) # 強調ワードの背景（赤系）
$focusBackColor   = [Drawing.Color]::FromArgb(255, 70, 60, 0)  # 注目キャラの発言の背景（金系）
$focusNameColor   = [Drawing.Color]::Gold                       # 注目キャラの名前の文字色
$boldFont = New-Object Drawing.Font($richTextBox.Font, [Drawing.FontStyle]::Bold)

# 注目中のキャラ（プレイヤーID + キャラ名）
$script:focusKeys = New-Object 'System.Collections.Generic.HashSet[string]'
# 表示した各発言の位置と情報（クリックされた名前の特定と、色の付け直しに使う）
$script:entries = New-Object 'System.Collections.Generic.List[object]'
$script:fileLabel = ""

# 色を付け直すときに表示位置が飛ばないよう、スクロール位置の保存・復元と描画の一時停止を使う
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class ChatlogViewerNative {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, ref POINT lParam);
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
}
"@

function Update-Title {
    $title = "監視中: " + $script:fileLabel
    if ($script:focusKeys.Count -gt 0) { $title += "　／　注目中: " + $script:focusKeys.Count + "人（名前をもう一度クリックで解除）" }
    $form.Text = $title
}

# 1件分の表示を、注目中かどうかに合わせて塗り直す
function Set-EntryStyle($entry) {
    $focused = $script:focusKeys.Contains($entry.Key)
    $richTextBox.Select($entry.Start, $entry.Length)
    $richTextBox.SelectionBackColor = if ($focused) { $focusBackColor } elseif ($entry.IsHighlight) { $keywordBackColor } else { $richTextBox.BackColor }
    $richTextBox.Select($entry.NameStart, $entry.NameLength)
    $richTextBox.SelectionColor = if ($focused) { $focusNameColor } else { $entry.Color }
    $richTextBox.SelectionFont = if ($focused) { $boldFont } else { $richTextBox.Font }
}

# 文字位置から、その位置にあるキャラ名の発言を探す（名前の右の空白部分も含む）
function Find-NameEntry([int]$index) {
    $list = $script:entries
    $lo = 0; $hi = $list.Count - 1; $found = $null
    while ($lo -le $hi) {
        $mid = [int][Math]::Floor(($lo + $hi) / 2)
        if ($list[$mid].Start -le $index) { $found = $list[$mid]; $lo = $mid + 1 } else { $hi = $mid - 1 }
    }
    if ($null -ne $found -and $index -ge $found.NameStart -and $index -lt ($found.NameStart + $found.ClickLength)) { return $found }
    return $null
}

# 指定した発言のキャラについて、注目モードのオン・オフを切り替える
function Switch-Focus($hit) {
    if (-not $script:focusKeys.Remove($hit.Key)) { [void]$script:focusKeys.Add($hit.Key) }

    # スクロール位置を覚えて描画を止め、同じキャラの過去の発言もまとめて塗り直す
    $WM_SETREDRAW = 0x000B; $EM_GETSCROLLPOS = 0x04DD; $EM_SETSCROLLPOS = 0x04DE
    $pos = New-Object ChatlogViewerNative+POINT
    [void][ChatlogViewerNative]::SendMessage($richTextBox.Handle, $EM_GETSCROLLPOS, [IntPtr]::Zero, [ref]$pos)
    [void][ChatlogViewerNative]::SendMessage($richTextBox.Handle, $WM_SETREDRAW, [IntPtr]::Zero, [IntPtr]::Zero)
    $caret = $richTextBox.SelectionStart
    try {
        foreach ($entry in $script:entries) {
            if ($entry.Key -eq $hit.Key) { Set-EntryStyle $entry }
        }
        $richTextBox.Select($caret, 0)
    } finally {
        [void][ChatlogViewerNative]::SendMessage($richTextBox.Handle, $EM_SETSCROLLPOS, [IntPtr]::Zero, [ref]$pos)
        [void][ChatlogViewerNative]::SendMessage($richTextBox.Handle, $WM_SETREDRAW, [IntPtr]1, [IntPtr]::Zero)
        $richTextBox.Invalidate()
    }
    Update-Title
}

# 名前をクリックしたら注目モードを切り替える（ドラッグで文字を選択したときは何もしない）
$richTextBox.add_MouseUp({
    param($sender, $e)
    if ($e.Button -ne [Windows.Forms.MouseButtons]::Left -or $richTextBox.SelectionLength -gt 0) { return }
    $hit = Find-NameEntry $richTextBox.GetCharIndexFromPosition($e.Location)
    if ($null -ne $hit) { Switch-Focus $hit }
})

# 名前の上ではマウスカーソルを指の形にして、クリックできることを示す
$richTextBox.add_MouseMove({
    param($sender, $e)
    $overName = $null -ne (Find-NameEntry $richTextBox.GetCharIndexFromPosition($e.Location))
    $want = if ($overName) { [Windows.Forms.Cursors]::Hand } else { [Windows.Forms.Cursors]::IBeam }
    if ($richTextBox.Cursor -ne $want) { $richTextBox.Cursor = $want }
})

# --- [中核機能] 1行分のログを解析して表示する関数 ---
function Add-LogLine($line) {
    # 空行やヘッダー行(等)を無視
    if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith("[")) { return }
    
    # タブ区切りでデータを分割（本文にタブが含まれても切れないよう最大6分割）
    $parts = $line.Split([char[]]"`t", 6)
    if ($parts.Length -lt 6) { return }

    # 各要素の抽出 (PSO2ログの標準インデックス)
    $time = if ($parts[0] -match "\d{2}:\d{2}:\d{2}") { $matches[0] } else { "00:00:00" }
    $type = $parts[2]   # チャット種別
    $name = $parts[4]   # キャラクター名
    $message = $parts[5] # 発言本文

    # --- 改行入りの発言への対応 ---
    # 改行を含む発言は "～" で囲まれ、発言内の改行は LF（`n）だけで記録される。
    # 囲みの " を外し、本文中で二重になっている "" を " に戻す。
    if ($message.Contains("`n") -and $message.Length -ge 2 -and $message.StartsWith('"') -and $message.EndsWith('"')) {
        $message = $message.Substring(1, $message.Length - 2).Replace('""', '"')
    }
    $message = $message.TrimEnd("`r", "`n")

    # --- キーワード強調判定 ---
    $isHighlight = $false
    foreach ($word in $script:highlightWords) {
        if ($null -ne $word -and $word -ne "" -and $message.Contains($word)) { 
            $isHighlight = $true
            break 
        }
    }

    # --- 名前の幅を揃える計算 (全角2/半角1バイトとして処理) ---
    # 日本語フォントで「:」の位置を縦に揃えるための処理です
    $encoding = [System.Text.Encoding]::GetEncoding(932)
    $currentByteCount = $encoding.GetByteCount($name)
    $maxByteWidth = 24 # 12文字すべて全角の場合の最大幅
    $padding = ""
    if ($currentByteCount -lt $maxByteWidth) { 
        $padding = " " * ($maxByteWidth - $currentByteCount) 
    }
    $fixedName = $name + $padding

    # 改行後の2行目以降は、本文の開始位置（「:」の後ろ）にそろえて字下げする
    $nameWidth = [Math]::Max($currentByteCount, $maxByteWidth)
    $indent = " " * ("[00:00:00] ".Length + $nameWidth + " : ".Length)
    $message = $message.Replace("`r", "").Replace("`n", "`n" + $indent)

    # 最終的な表示形式の組み立て
    $displayText = "[$time] $fixedName : $message`n"

    # --- 種別ごとの文字色設定 ---
    $color = switch ($type) {
        "PUBLIC" { [Drawing.Color]::White }
        "PARTY"  { [Drawing.Color]::SkyBlue }
        "REPLY"  { [Drawing.Color]::HotPink }
        "GUILD"  { [Drawing.Color]::Orange }
        "GROUP"  { [Drawing.Color]::Lime }
        Default  { [Drawing.Color]::LightGray }
    }

    # ウィンドウが表示されている間のみ更新を実行（終了時のエラー防止）
    if ($form.Visible) {
        $start = $richTextBox.TextLength
        $richTextBox.Select($start, 0)
        # 背景色の設定（強調ワードがあれば赤系、なければ黒）
        $richTextBox.SelectionBackColor = if ($isHighlight) { $keywordBackColor } else { $richTextBox.BackColor }
        $richTextBox.SelectionColor = $color
        $richTextBox.SelectionFont = $richTextBox.Font
        $richTextBox.AppendText($displayText)

        # クリック判定と注目モードの塗り直しのために位置を記録する
        $entry = [pscustomobject]@{
            Start       = $start
            Length      = $displayText.Length
            NameStart   = $start + "[$time] ".Length
            NameLength  = $name.Length
            ClickLength = $fixedName.Length
            Key         = $parts[3] + "`t" + $name   # プレイヤーID + キャラ名
            Color       = $color
            IsHighlight = $isHighlight
        }
        $script:entries.Add($entry)
        if ($script:focusKeys.Contains($entry.Key)) { Set-EntryStyle $entry }

        # 背景色をリセットして最新行へスクロール
        $richTextBox.Select($richTextBox.TextLength, 0)
        $richTextBox.SelectionBackColor = $richTextBox.BackColor
        $richTextBox.ScrollToCaret()
    }
}

# --- [監視機能] ログファイルを定期的にチェックするタイマー ---
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 1000 # 1000ms = 1秒ごとに実行
$script:reader = $null
$script:lastFile = ""
$script:pending = "" # まだ行末（CRLF）まで書き込まれていない読みかけの1件分

$timer.add_Tick({
    try {
        # 最新のChatLog*.txtを取得
        $currentFile = Get-ChildItem -Path $logDir -Filter "ChatLog*.txt" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
        
        if ($null -eq $currentFile) {
            $form.Text = "エラー: ログが見つかりません"
            return
        }

        # 新しいファイルが生成された場合、読み込み対象を切り替え
        if ($currentFile -ne $script:lastFile) {
            if ($null -ne $script:reader) { 
                $script:reader.Close()
                $script:reader.Dispose()
            }
            # PSO2のログはUnicode(UTF-16)なのでエンコードを指定して開く
            $fs = [System.IO.File]::Open($currentFile, 'Open', 'Read', 'ReadWrite')
            $script:reader = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::Unicode)
            $script:lastFile = $currentFile
            $script:pending = ""
            $script:fileLabel = [System.IO.Path]::GetFileName($currentFile)
            Update-Title
        }

        # 未読部分をまとめて読み取り、1件ずつAdd-LogLineへ渡す。
        # ログの1件の区切りは CRLF。発言内の改行は LF だけなので、
        # ReadLine（LFでも区切ってしまう）ではなく CRLF で分割する。
        $chunk = $script:reader.ReadToEnd()
        if ($chunk.Length -gt 0) {
            $records = ($script:pending + $chunk).Split([string[]]@("`r`n"), [System.StringSplitOptions]::None)
            # 最後の要素は CRLF がまだ来ていない書きかけの可能性があるので次回に回す
            $script:pending = $records[$records.Length - 1]
            for ($i = 0; $i -lt $records.Length - 1; $i++) {
                Add-LogLine $records[$i]
            }
        }
    } catch {
        # タイマー内での予期せぬエラーは無視してアプリの強制終了を防ぐ
    }
})

# --- [終了処理] EXE化した際のリソース解放 ---
$form.add_FormClosing({
    $timer.Stop()
    $timer.Dispose()
    if ($null -ne $script:reader) {
        $script:reader.Close()
        $script:reader.Dispose()
    }
    # ウィンドウを閉じた際、完全にプロセスを終了させる
    [System.Windows.Forms.Application]::Exit()
})

# 画面が表示されたら監視を開始
$form.add_Shown({ $timer.Start() })

# アプリケーションの起動
$form.ShowDialog() | Out-Null