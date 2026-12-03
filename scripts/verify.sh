#!/bin/zsh
# 완료 조건을 스냅숏과 측정값으로 확인합니다. 결과는 output/verify/에 남습니다.
#
#   scripts/build.sh && scripts/verify.sh
#
# 이전 결과를 지우고 시작하고, 스냅숏 실행이 하나라도 실패하면 전체를 실패로 봅니다.
# 그래서 옛 결과 파일이 남아 통과로 보이는 일이 없습니다. 판정 요약은 output/verify/SUMMARY.txt에도 남습니다.
# 끝나면 결과 파일에 든 이 기기의 경로(홈 폴더, 임시 폴더)를 가립니다(scripts/check-private.py --redact).
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p output/verify tmp
find output/verify -type f -delete
out="$PWD/output/verify"
log="$out/snap.log"
size=1000x690
failed_snaps=0
[ -x tmp/shot ] && [ tmp/shot -nt scripts/shot.swift ] || swiftc -O scripts/shot.swift -o tmp/shot || exit 1

# 스냅숏 하나를 찍습니다. 실패하거나 결과 파일이 없으면 기록해 둡니다.
snap() {
  local file="$1" png="$2"
  shift 2
  if ! scripts/snap.sh "$file" "$png" "$@" >> "$log" 2>&1 || [ ! -s "$png" ]; then
    echo "  스냅숏 실패: ${png:t}" | tee -a "$log"
    failed_snaps=$((failed_snaps + 1))
  fi
}

echo "== 1. fixture 세 개: 라이트·다크 스냅숏과 조판 측정"
for name in 01-korean-handoff 02-english-readme 03-images-typesetting; do
  for mode in light dark; do
    snap "fixtures/$name.md" "$out/$name-$mode.png" -size $size -appearance $mode -metrics "$out/$name-$mode.json"
  done
done

echo "== 2. 요소별 스냅숏(표, 넓은 표와 가로 스크롤, 이미지, 인용문, 목록, 각주)"
snap fixtures/01-korean-handoff.md "$out/element-table.png" -size $size -scrollTo "구조"
snap fixtures/03-images-typesetting.md "$out/element-wide-table.png" -size $size -scrollTo "6-B"
snap fixtures/03-images-typesetting.md "$out/element-wide-table-scrolled.png" -size $size -scrollTo "6-B" \
  -tableScroll 10000 -metrics "$out/table-scroll.json"
snap fixtures/03-images-typesetting.md "$out/element-image.png" -size $size -scrollTo "2-A"
snap fixtures/03-images-typesetting.md "$out/element-image-2.png" -size $size -scrollTo "3-A"
snap fixtures/03-images-typesetting.md "$out/element-image-3.png" -size $size -scrollTo "5-A"
snap fixtures/03-images-typesetting.md "$out/element-blockquote.png" -size $size -scrollTo "1 들어가며"
snap fixtures/03-images-typesetting.md "$out/element-list.png" -size $size -scrollTo "4-B"
snap fixtures/03-images-typesetting.md "$out/element-footnotes.png" -size $size -scrollTo "이 글에 대하여"

echo "== 3. 코드 블록 가로 스크롤"
snap fixtures/02-english-readme.md "$out/code-scroll-before.png" -size $size -scrollTo "Getting Started"
snap fixtures/02-english-readme.md "$out/code-scroll-after.png" -size $size -scrollTo "Getting Started" \
  -codeScroll 10000 -metrics "$out/code-scroll.json"

echo "== 4. 토큰 파일을 고치면 실행 중에 다시 그리는지"
tokens="$PWD/tmp/verify-tokens.json"
cp Sources/MdrKit/Resources/tokens.json "$tokens"
export MDR_TOKENS="$tokens"
snap fixtures/01-korean-handoff.md "$out/hot-reload-before.png" -size $size -metrics "$out/hot-reload-before.json"
# 앱이 뜬 지 1.5초 뒤에 글자 크기와 배경색을 바꿉니다. 스냅숏은 3초 뒤에 찍습니다.
( sleep 1.5
  python3 - "$tokens" <<'PY'
import json, sys
path = sys.argv[1]
tokens = json.load(open(path))
tokens["baseSize"] = 20
tokens["colors"]["light"]["background"] = "#FFF1CC"
json.dump(tokens, open(path, "w"), ensure_ascii=False, indent=2)
PY
) &
snap fixtures/01-korean-handoff.md "$out/hot-reload-after.png" -size $size -wait 3 -metrics "$out/hot-reload-after.json"
wait

echo "== 4-2. 토큰 파일에 오류가 있으면 알리고 직전 값을 유지하는지"
( sleep 1.5; print -r -- '{ "baseSize": "크게" }' > "$tokens" ) &
snap fixtures/01-korean-handoff.md "$out/hot-reload-error.png" -size $size -wait 3 -metrics "$out/hot-reload-error.json"
wait
unset MDR_TOKENS

echo "== 4-3. 문서 파일이 바뀌면 읽던 자리를 지키며 다시 그리는지"
doc="$PWD/tmp/verify-doc.md"
cp fixtures/03-images-typesetting.md "$doc"
( sleep 1.5; print -r -- $'\n\n## 새로 붙인 절\n\n실행 중에 덧붙인 문단입니다.' >> "$doc" ) &
snap "$doc" "$out/document-reload.png" -size $size -scrollTo "4-C" -wait 3 -metrics "$out/document-reload.json"
wait

echo "== 4-4. 줄바꿈 전략 대조: 어절 단위(기본) / 시스템 표준 / 전략 없음"
for strategy in standard none; do
  print -r -- "{\"body\": {\"lineBreak\": \"$strategy\"}}" > "tmp/verify-linebreak-$strategy.json"
  export MDR_TOKENS="$PWD/tmp/verify-linebreak-$strategy.json"
  snap fixtures/03-images-typesetting.md "$out/linebreak-$strategy.png" -size $size -metrics "$out/linebreak-$strategy.json"
done
unset MDR_TOKENS

echo "== 5. 문서별 스크롤 위치 기억"
# 먼저 맨 위로 옮긴 채 닫아 저장된 자리를 0으로 만듭니다. 그래야 이전 실행이 남긴 값으로 통과하지 않습니다.
snap fixtures/03-images-typesetting.md "$out/scroll-memory-0-reset.png" -size $size -persist YES -scrollFraction 0 \
  -metrics "$out/scroll-memory-0.json"
snap fixtures/03-images-typesetting.md "$out/scroll-memory-1-saved.png" -size $size -persist YES \
  -scrollTo "4-C" -metrics "$out/scroll-memory-1.json"
snap fixtures/03-images-typesetting.md "$out/scroll-memory-2-restored.png" -size $size -persist YES \
  -metrics "$out/scroll-memory-2.json"
# 다른 문서는 영향을 받지 않아야 합니다.
snap fixtures/02-english-readme.md "$out/scroll-memory-3-other.png" -size $size -persist YES \
  -metrics "$out/scroll-memory-3.json"

echo "== 6. 메뉴 동작: 글자 크게 두 번, 본문 폭 넓게 한 번, 사이드바 가리기"
snap fixtures/03-images-typesetting.md "$out/menu-zoom-wide-nosidebar.png" -size $size \
  -perform "zoomIn:,zoomIn:,widenMeasure:,toggleSidebar:" -wait 1.2 -metrics "$out/menu.json"

echo "== 7. 목차에서 제목을 고르면 그 자리로 이동"
snap fixtures/03-images-typesetting.md "$out/outline-jump.png" -size $size -outlineRow 21 -metrics "$out/outline-jump.json"

echo "== 8. 탭과 런처(-steps로 메뉴 동작과 런처 입력을 차례로 하고 단계마다 상태를 기록)"
tabs="$PWD/fixtures/tabs"
snap "$tabs/index.md" "$out/tabs-open.png" -size $size -metrics "$out/tabs-open.json" -steps \
  "open:$tabs/notes/second.md;open:$tabs/archive/old-plan.md;perform:selectTabByNumber:@1;open:$tabs/notes/second.md;perform:selectTabByNumber:@9;perform:selectTabByNumber:@2;close;perform:reopenClosedTab:;perform:selectTabByNumber:@1;close;perform:reopenClosedTab:;perform:showPreviousTab:;perform:showNextTab:"
snap "$tabs/index.md" "$out/tabs-launcher.png" -size $size -metrics "$out/tabs-launcher.json" -steps \
  "perform:showLauncher:;wait:1;snap:$out/launcher-empty.png;type:READ;snap:$out/launcher-readme.png;type:sec;key:return;perform:selectTabByNumber:@1;perform:showLauncher:;type:#다섯;key:return;perform:newTab:;snap:$out/launcher-new-tab.png;key:escape;perform:newTab:;type:old;key:return;perform:showLauncher:;type:sec;key:return;perform:showLauncher:;key:up;key:down;key:down"
snap "$tabs/index.md" "$out/tabs-links.png" -size $size -metrics "$out/tabs-links.json" -steps \
  "scrollTo:셋째 절;click:두 번째 문서로;click:첫 문서로;perform:selectTabByNumber:@2;perform:goBack:;click:1;perform:goBack:;perform:goForward:"

echo "== 9. 시작 화면(문서 없이 켜기, Dock 아이콘 누르기, 문서나 링크로 켜기)"
# 파일 없이 켜면 시작 화면이 뜬 뒤 단계를 시작합니다. reopen은 Dock 아이콘을 누르면 오는 Apple Event를 자기에게 보냅니다.
snap - "$out/start.png" -size $size -startScreen YES -assumeTailscale off -metrics "$out/start.json" -steps \
  "snap:$out/start-empty.png;perform:showLauncher:;perform:newTab:;drop:$tabs/index.md,$tabs/notes/second.md;wait:1;close;close;reopen;wait:0.3;snap:$out/start-recent.png;type:ind;key:escape;type:sec;key:return;close;reopen;open:$tabs/archive/old-plan.md;close;reopen;url:mdr://100.100.1.1:4000/tok/remote.md;wait:0.5"
snap - "$out/start-dark.png" -size $size -startScreen YES -appearance dark -metrics "$out/start-dark.json"
snap "$tabs/index.md" "$out/start-argv.png" -size $size -startScreen YES -metrics "$out/start-argv.json"
# mdr 명령과 링크 누르기는 LaunchServices(open)로 켭니다. 그 실행은 앱이 스스로 적은 PID로만 끝냅니다.
app_bundle="${MDR_APP:-build/Build/Products/Debug/mdr.app}"
open_launch() {
  local name=$1; shift
  rm -f "${out:?}/${name:?}.pid"
  open -n -a "${app_bundle:A}" "$@" --args -startScreen YES -assumeTailscale off -size $size -metrics "$out/$name.json" \
    -snapshot "$out/$name.png" -exit YES -ApplePersistenceIgnoreState YES -pidFile "$out/$name.pid"
  for i in {1..40}; do [ -s "$out/$name.json" ] && break; sleep 0.5; done
  sleep 1
  local pid=$(cat "$out/$name.pid" 2>/dev/null)
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then echo "  ${name}: 스스로 끝나지 않아 PID $pid를 끝냄" | tee -a "$log"; kill "$pid"; fi
  rm -f "${out:?}/${name:?}.pid"
  [ -s "$out/$name.json" ] || { echo "  스냅숏 실패: $name" | tee -a "$log"; failed_snaps=$((failed_snaps + 1)); }
}
open_launch start-open-file "$tabs/index.md"
open_launch start-open-link "mdr://100.100.1.1:4000/tok/remote.md"

echo "== 요약"
python3 - "$out" "$failed_snaps" <<'PY' | tee "$out/SUMMARY.txt"
import json, os, subprocess, sys, datetime, statistics
out, failed_snaps = sys.argv[1], int(sys.argv[2])
commit = subprocess.run(["git", "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip()
# 결과 폴더(output/)는 이 스크립트가 바꾸므로 빼고 봅니다.
dirty = subprocess.run(["git", "status", "--porcelain", "--", ".", ":!output"], capture_output=True, text=True).stdout.strip() != ""
print(f"검증 시각 {datetime.datetime.now():%Y-%m-%d %H:%M}, 커밋 {commit}{' + 커밋하지 않은 변경' if dirty else ''}")

def load(name):
    return json.load(open(os.path.join(out, name)))

def pixel(name, x, y):
    result = subprocess.run(["tmp/shot", "pixel", os.path.join(out, name), str(x), str(y)], capture_output=True, text=True)
    return [float(value) for value in result.stdout.split()]

ok = True
def check(label, condition, detail):
    global ok
    ok = ok and bool(condition)
    print(("  통과  " if condition else "  실패  ") + label + " — " + detail)

check("스냅숏 실행", failed_snaps == 0, f"실패 {failed_snaps}건 (자세한 내용은 snap.log)")

expected = {
    # 원문에서 센 값: 이미지 문법, 코드 울타리 쌍, 표, 인용문 문단, 각주 정의
    "01-korean-handoff": dict(imageCount=0, codeBlockCount=0, tableCount=1, quoteParagraphCount=0, footnoteCount=0),
    "02-english-readme": dict(imageCount=0, codeBlockCount=3, tableCount=0, quoteParagraphCount=0, footnoteCount=0),
    "03-images-typesetting": dict(imageCount=3, codeBlockCount=1, tableCount=2, quoteParagraphCount=1, footnoteCount=8),
}

for name in ["01-korean-handoff", "02-english-readme", "03-images-typesetting"]:
    m = load(f"{name}-light.json")
    print(f"{name} ({m['script']})")

    cpl = m["charactersPerLine"]
    low, high = (35, 45) if m["script"] == "hangul" else (60, 75)
    if cpl["count"] >= 10:
        check("한 줄 글자 수", low <= cpl["median"] <= high and low <= cpl["p10"] and cpl["p90"] <= high,
              f'중앙값 {cpl["median"]}자, 10%~90% 구간 {cpl["p10"]}~{cpl["p90"]}자, 최대 {cpl["max"]}자 ({cpl["count"]}줄), 목표 {low}~{high}자')
    else:
        print(f'  참고  한 줄 글자 수 — 들여쓰지 않은 본문 줄이 {cpl["count"]}줄뿐이라 판정하지 않음(문서가 대부분 목록)')

    body, everything, table = m["bodyLineBreaks"], m["allLineBreaks"], m["tableLineBreaks"]
    check("낱말 안 줄바꿈(본문·목록·인용문·각주)", everything["insideWord"] == 0 and everything["breaks"] > 0,
          f'{everything["insideWord"]}건 / 줄바꿈 {everything["breaks"]}건 (그중 본문 {body["breaks"]}건), 줄보다 긴 낱말 때문에 끊긴 것 {everything["forcedByLongWord"]}건')
    if m["tableCount"]:
        check("낱말 안 줄바꿈(표 칸)", table["insideWord"] == 0 and table["breaks"] > 0,
              f'{table["insideWord"]}건 / 줄바꿈 {table["breaks"]}건, 칸보다 긴 낱말 때문에 끊긴 것 {table["forcedByLongWord"]}건')

    ratio = m["bodyLineHeight"] / m["bodySize"]
    low_ratio, high_ratio = (1.6, 1.75) if m["script"] == "hangul" else (1.5, 1.75)
    check("행간", m["measuredBodyLineHeights"] == [m["bodyLineHeight"]] and low_ratio <= ratio <= high_ratio,
          f'실제 배치된 줄 높이 {m["measuredBodyLineHeights"]}pt = 글자 크기 {m["bodySize"]}pt의 {ratio:.2f}배')

    # 실제로 배치된 줄의 왼쪽 끝과 가장 긴 줄의 폭으로 판정합니다.
    left, widest, measure, view = m["bodyLeft"], m["bodyMaxLineWidth"], m["measure"], m["viewWidth"]
    right = view - left - measure
    check("본문 폭 제한", 0.9 * measure <= widest <= measure + 0.5,
          f'가장 긴 줄 {widest}pt ≤ 본문 폭 {measure}pt (본문 영역 {view}pt)')
    check("가운데 정렬", abs(left - right) <= 1 and left > 0,
          f'배치된 줄의 왼쪽 여백 {left}pt, 오른쪽 여백 {right}pt')

    sizes = {}
    for heading in m["headings"]:
        sizes.setdefault(heading["level"], []).append(heading)
    levels = sorted(level for level in sizes if level <= 4)
    scale_ok, parts = True, []
    for upper, lower in zip(levels, levels[1:]):
        r = sizes[upper][0]["size"] / sizes[lower][0]["size"]
        scale_ok = scale_ok and lower == upper + 1 and 1.17 <= r <= 1.27
        parts.append(f'h{upper} {sizes[upper][0]["size"]}pt ÷ h{lower} {sizes[lower][0]["size"]}pt = {r:.2f}')
    if len(levels) >= 2:
        check("제목 modular scale(1.2~1.25배)", scale_ok, ", ".join(parts))
    spaced = [h for h in m["headings"] if h["gapAbove"] >= 0]
    check("제목 위 여백이 아래보다 큼", spaced and all(h["gapAbove"] > h["gapBelow"] for h in spaced),
          f'제목 {len(spaced)}개 모두 위 > 아래 (위 중앙값 {statistics.median(h["gapAbove"] for h in spaced):.0f}pt, 아래 중앙값 {statistics.median(h["gapBelow"] for h in spaced):.0f}pt)')

    counts = {key: m[key] for key in expected[name]}
    check("블록 개수가 원문과 같음", counts == expected[name],
          f'이미지 {m["imageCount"]}, 코드 블록 {m["codeBlockCount"]}, 표 {m["tableCount"]}, 인용문 문단 {m["quoteParagraphCount"]}, 각주 {m["footnoteCount"]}')
    check("목차", m["outlineCount"] > 0, f'{m["outlineCount"]}줄')

    # 테마는 스냅숏의 픽셀로 봅니다. 본문 영역 오른쪽 여백의 한 점입니다.
    light_pixel, dark_pixel = pixel(f"{name}-light.png", 0.97, 0.5), pixel(f"{name}-dark.png", 0.97, 0.5)
    check("라이트·다크 테마", len(light_pixel) == 3 and len(dark_pixel) == 3 and min(light_pixel) > 0.9 and max(dark_pixel) < 0.2,
          f'배경 픽셀 라이트 {light_pixel}, 다크 {dark_pixel}')

print("문서 공통")
reference = load("03-images-typesetting-light.json")["allLineBreaks"]
standard, none = load("linebreak-standard.json")["allLineBreaks"], load("linebreak-none.json")["allLineBreaks"]
check("어절 단위 줄바꿈의 효과", none["insideWord"] > 50 and standard["insideWord"] > 0 and reference["insideWord"] == 0,
      f'낱말 안 줄바꿈: 전략 없음 {none["insideWord"]}건, 시스템 표준 {standard["insideWord"]}건, mdr 기본값 {reference["insideWord"]}건 (예: {standard["samples"][:2]})')

c = load("code-scroll.json")["codeBlock"]
limit = c["contentWidth"] - c["visibleWidth"]
check("코드 블록 가로 스크롤", limit > 0 and abs(c["scrolledTo"] - limit) < 1,
      f'내용 폭 {c["contentWidth"]:.0f}pt, 보이는 폭 {c["visibleWidth"]:.0f}pt, 끝까지({c["scrolledTo"]:.0f}pt) 스크롤됨')

t = load("table-scroll.json")["tableBlock"]
limit = t["contentWidth"] - t["visibleWidth"]
check("넓은 표 가로 스크롤", limit > 0 and abs(t["scrolledTo"] - limit) < 1 and t["visibleWidth"] > load("table-scroll.json")["measure"],
      f'표 폭 {t["contentWidth"]:.0f}pt, 보이는 폭 {t["visibleWidth"]:.0f}pt(본문 폭 {load("table-scroll.json")["measure"]}pt보다 넓게 사용), 끝까지({t["scrolledTo"]:.0f}pt) 스크롤됨')

before, after = load("hot-reload-before.json"), load("hot-reload-after.json")
after_pixel = pixel("hot-reload-after.png", 0.97, 0.5)
check("토큰 즉시 반영", before["bodySize"] == 16 and after["bodySize"] == 20 and after["tokenReloads"] >= 1
      and len(after_pixel) == 3 and after_pixel[2] < 0.85,
      f'실행 중 다시 읽은 횟수 {after["tokenReloads"]}, 본문 크기 {before["bodySize"]}pt → {after["bodySize"]}pt, 바뀐 배경 픽셀 {after_pixel} (앱을 다시 시작하지 않음)')

error = load("hot-reload-error.json")
# 띠의 오른쪽 끝을 봅니다. 가운데는 오류 메시지의 글자가 걸릴 수 있습니다.
band = pixel("hot-reload-error.png", 0.97, 0.992)
check("토큰 오류 처리", error["tokenError"] != "" and error["bodySize"] == 20 and len(band) == 3 and band[0] > 0.9 and band[1] < 0.5,
      f'오류 메시지 "{error["tokenError"]}", 본문 크기는 직전 값 {error["bodySize"]}pt 유지, 창 아래 띠 픽셀 {band}')

reloaded, original = load("document-reload.json"), load("03-images-typesetting-light.json")
check("문서 변경 반영", reloaded["outlineCount"] == original["outlineCount"] + 1 and reloaded["topHeading"].startswith("4-C"),
      f'목차 {original["outlineCount"]}줄 → {reloaded["outlineCount"]}줄, 화면 맨 위 절은 그대로 "{reloaded["topHeading"]}"')

s0, s1, s2, s3 = (load(f"scroll-memory-{i}.json") for i in range(4))
check("스크롤 위치 기억", s0["topCharacterIndex"] == 0 and s1["topCharacterIndex"] > 0 and s1["topCharacterIndex"] == s2["topCharacterIndex"],
      f'처음 {s0["topCharacterIndex"]} → 저장한 위치 {s1["topCharacterIndex"]}("{s1["topHeading"]}") → 다시 열었을 때 {s2["topCharacterIndex"]}("{s2["topHeading"]}")')
check("스크롤 위치는 문서별", s3["topCharacterIndex"] == 0, f'다른 문서의 위치 {s3["topCharacterIndex"]}')

base, menu = load("03-images-typesetting-light.json"), load("menu.json")
check("메뉴: 글자 크기", menu["fontScale"] == 1.125 and menu["bodySize"] == 18,
      f'배율 {menu["fontScale"]}, 본문 {base["bodySize"]}pt → {menu["bodySize"]}pt')
check("메뉴: 본문 폭", menu["measureScale"] == 1.125 and abs(menu["measure"] - base["measure"] * 1.125 * 1.125) <= 1,
      f'배율 {menu["measureScale"]}, 본문 폭 {base["measure"]}pt → {menu["measure"]}pt (글자 크기 배율 포함)')
check("메뉴: 사이드바 가리기", menu["sidebarCollapsed"] and menu["viewWidth"] > base["viewWidth"],
      f'본문 영역 폭 {base["viewWidth"]}pt → {menu["viewWidth"]}pt')
check("메뉴 동작 뒤에도 문서 맨 위 유지", menu["scrollOffset"] == 0, f'스크롤 위치 {menu["scrollOffset"]}pt')

jump = load("outline-jump.json")
check("목차 이동", jump["outlineRowTitle"] != "" and jump["topHeading"] == jump["outlineRowTitle"],
      f'목차 22번째 줄 "{jump["outlineRowTitle"]}" → 화면 맨 위 절 "{jump["topHeading"]}" (목차 {jump["outlineCount"]}줄)')

print("탭과 런처")
t = load("tabs-open.json")["steps"]
check("새 문서는 지금 탭 오른쪽의 새 탭", t[1]["tabs"] == ["index.md", "second.md"] and t[2]["tabs"] == ["index.md", "second.md", "old-plan.md"]
      and t[2]["windowGroups"] == 1 and t[2]["selected"] == 2,
      f'탭 {t[2]["tabs"]}, 창(탭 묶음) {t[2]["windowGroups"]}개')
check("⌘1·⌘9", t[3]["selected"] == 0 and t[5]["selected"] == 2, f'⌘1 → {t[3]["selected"] + 1}번째, ⌘9 → {t[5]["selected"] + 1}번째(마지막)')
check("이미 열린 문서는 그 탭으로", t[4]["tabs"] == t[2]["tabs"] and t[4]["selected"] == 1 and t[4]["documentCount"] == 3,
      f'second.md를 다시 열었을 때 탭 {len(t[4]["tabs"])}개, {t[4]["selected"] + 1}번째 탭')
check("⌘⇧T는 닫은 자리에 다시 엶", t[7]["tabs"] == ["index.md", "old-plan.md"] and t[8]["tabs"] == t[2]["tabs"] and t[8]["selected"] == 1
      and t[11]["tabs"] == t[2]["tabs"] and t[11]["selected"] == 0,
      f'가운데 탭 닫기 {t[7]["tabs"]} → 다시 열기 {t[8]["tabs"]}({t[8]["selected"] + 1}번째), 첫 탭 닫기 {t[10]["tabs"]} → {t[11]["selected"] + 1}번째')
check("다음·이전 탭(끝에서 돎)", t[12]["selected"] == 2 and t[13]["selected"] == 0, f'첫 탭에서 ⌃⇧⇥ → {t[12]["selected"] + 1}번째, ⌃⇥ → {t[13]["selected"] + 1}번째')
check("⇧⌘T는 닫은 탭 다시 열기만 씀", load("tabs-open.json")["shiftCommandT"] == ["닫은 탭 다시 열기"],
      f'⇧⌘T 항목 {load("tabs-open.json")["shiftCommandT"]} (AppKit의 "탭 막대 보기"에서 뗌)')

l = load("tabs-launcher.json")["steps"]
rows = lambda entry: [(r["title"], r["detail"], r["tag"]) for r in entry.get("launcherRows", [])]
check("런처: 빈 입력은 열린 탭과 최근 문서", l[2]["launcherVisible"] and rows(l[2])[0] == ("index.md", "tabs", "열린 탭") and rows(l[2])[-1][0] == "파일 선택 창 열기…",
      f'{rows(l[2])}')
readme = [r for r in rows(l[4]) if r[0] == "README.md"]
check("런처: 같은 이름은 폴더로 가름", sorted(r[1] for r in readme) == ["archive", "notes"], f'README.md 후보 {readme}')
check("런처: 퍼지 검색과 Enter로 새 탭", rows(l[6])[0][0] == "second.md" and l[7]["tabs"] == ["index.md", "second.md"] and not l[7]["launcherVisible"],
      f'"sec" → 첫 줄 {rows(l[6])[0]}, Enter 뒤 탭 {l[7]["tabs"]}')
check("런처: #으로 제목 이동", rows(l[10])[0][0] == "다섯째 절" and l[11]["topHeading"] == "다섯째 절",
      f'"#다섯" → {rows(l[10])[:1]}, Enter 뒤 화면 맨 위 절 "{l[11]["topHeading"]}"')
check("⌘T: 빈 탭과 런처, 닫으면 빈 탭도 사라짐", l[12]["tabs"] == ["index.md", "새 탭", "second.md"] and l[12]["launcherVisible"]
      and l[14]["tabs"] == ["index.md", "second.md"] and l[14]["selected"] == 0,
      f'⌘T 뒤 {l[12]["tabs"]}, Esc 뒤 {l[14]["tabs"]}({l[14]["selected"] + 1}번째 탭으로 돌아감)')
check("⌘T에서 고른 문서는 빈 탭 자리에", l[17]["tabs"] == ["index.md", "old-plan.md", "second.md"] and l[17]["selected"] == 1,
      f'"old" Enter 뒤 {l[17]["tabs"]}')
check("런처: 열린 탭을 고르면 그 탭으로", l[20]["tabs"] == l[17]["tabs"] and l[20]["selected"] == 2 and l[20]["documentCount"] == 3,
      f'"sec" Enter 뒤 {l[20]["selected"] + 1}번째 탭, 문서 {l[20]["documentCount"]}개')
check("런처: 화살표로 고르기(끝에서 돎)", [l[i]["launcherSelected"] for i in (21, 22, 23, 24)] == [0, l[21]["launcherRowCount"] - 1, 0, 1],
      f'선택 줄 {[l[i]["launcherSelected"] for i in (21, 22, 23, 24)]} / {l[21]["launcherRowCount"]}줄')

k = load("tabs-links.json")["steps"]
check("문서 안 링크는 새 탭, 열린 문서는 그 탭", k[2]["tabs"] == ["index.md", "second.md"] and k[2]["selected"] == 1 and k[3]["selected"] == 0 and k[3]["documentCount"] == 2,
      f'링크 → {k[2]["tabs"]}, 첫 문서로 돌아가는 링크 → {k[3]["selected"] + 1}번째 탭(새 탭 없음)')
check("탭을 오가도 읽던 자리 유지", k[1]["topHeading"] == "셋째 절" and k[3]["topCharacterIndex"] == k[1]["topCharacterIndex"],
      f'{k[1]["topCharacterIndex"]}번 글자("{k[1]["topHeading"]}") → 다른 탭에 갔다 와서 {k[3]["topCharacterIndex"]}번 글자')
check("⌘[: 더 돌아갈 곳이 없으면 이 탭을 연 탭으로", k[4]["selected"] == 1 and k[5]["selected"] == 0, f'second.md에서 ⌘[ → {k[5]["selected"] + 1}번째 탭')
check("⌘[와 ⌘]", (k[6]["back"], k[7]["back"], k[7]["forward"], k[8]["back"], k[8]["forward"]) == (1, 0, 1, 1, 0)
      and k[8]["topCharacterIndex"] == k[6]["topCharacterIndex"],
      f'각주 이동 뒤 맨 위 {k[6]["topCharacterIndex"]}, ⌘[ 뒤 {k[7]["topCharacterIndex"]}, ⌘] 뒤 {k[8]["topCharacterIndex"]}')

print("시작 화면")
s = load("start.json")["steps"]
def srows(state):
    return [(r["title"], r["tag"]) for r in state.get("startRows", [])]
check("문서 없이 켜면 시작 화면, 입력칸에 커서", s[0]["startVisible"] and s[0]["startFieldFocused"] and s[0]["tabs"] == ["mdr"]
      and s[0]["startShows"] == 1 and s[0]["documentCount"] == 0,
      f'탭 {s[0]["tabs"]}, 입력칸 커서 {s[0]["startFieldFocused"]}, 목록 제목 "{s[0]["startSection"]}"')
check("시작 화면의 ⇧⌘P·⌘T는 그 입력칸으로", all(not s[i]["launcherVisible"] and s[i]["tabs"] == ["mdr"] and s[i]["startFieldFocused"] for i in (2, 3)),
      f'⇧⌘P 뒤 런처 {s[2]["launcherVisible"]}, ⌘T 뒤 탭 {s[3]["tabs"]}')
check("끌어다 놓기: 첫 문서가 시작 화면 자리에, 나머지는 오른쪽", s[5]["tabs"] == ["index.md", "second.md"] and not s[5]["startVisible"]
      and s[5]["windowGroups"] == 1 and s[5]["frame"] == s[0]["frame"],
      f'탭 {s[5]["tabs"]}, 창 {s[5]["windowGroups"]}개, 자리 {s[0]["frame"]} → {s[5]["frame"]}')
check("Dock 아이콘(rapp): 창이 없으면 시작 화면, 최근 문서는 최근 순", s[7]["tabs"] == [] and s[8]["startVisible"] and s[8]["startShows"] == 2
      and srows(s[8])[:2] == [("second.md", "최근"), ("index.md", "최근")] and s[8]["startSection"] == "최근 문서" and s[8]["startFieldFocused"],
      f'창을 모두 닫은 뒤 rapp → 목록 {srows(s[8])}')
check("시작 화면 검색과 esc", srows(s[11])[0][0] == "index.md" and s[12]["startQuery"] == "" and s[12]["startVisible"]
      and srows(s[13])[0][0] == "second.md",
      f'"ind" → {srows(s[11])[0]}, esc 뒤 입력 "{s[12]["startQuery"]}", "sec" → {srows(s[13])[0]}')
check("검색해 ↩로 연 문서가 그 창의 탭", s[14]["tabs"] == ["second.md"] and not s[14]["startVisible"] and s[14]["frame"] == s[0]["frame"],
      f'↩ 뒤 탭 {s[14]["tabs"]}, 시작 화면 {s[14]["startVisible"]}')
check("다른 길(⌘O·Finder와 같은 경로)과 mdr:// 링크도 시작 화면 자리에", s[17]["tabs"] == ["old-plan.md"] and not s[17]["startVisible"]
      and s[20]["tabs"] == ["remote.md"] and not s[20]["startVisible"] and s[20]["windowGroups"] == 1,
      f'파일 열기 뒤 {s[17]["tabs"]}, 링크 뒤 {s[20]["tabs"]}')
launches = {name: load(f"{name}.json") for name in ("start-argv", "start-open-file", "start-open-link")}
check("문서나 링크로 켜면 시작 화면이 뜨지 않음", all(m.get("startScreenShows") == 0 for m in launches.values())
      and launches["start-open-link"].get("windowTitle") == "remote.md",
      ", ".join(f'{k} {v.get("startScreenShows")}번({v.get("windowTitle")})' for k, v in launches.items()))
dark = load("start-dark.json")["final"]
light_bg, dark_bg = pixel("start-empty.png", 0.08, 0.6), pixel("start-dark.png", 0.08, 0.6)
check("시작 화면 배경은 문서 창과 같은 색(라이트·다크)", dark["startVisible"] and len(light_bg) == 3 and min(light_bg) > 0.9
      and len(dark_bg) == 3 and max(dark_bg) < 0.3, f'배경 픽셀 라이트 {light_bg}, 다크 {dark_bg}')

print("전체 결과:", "통과" if ok else "실패 있음")
sys.exit(0 if ok else 1)
PY
result=${pipestatus[1]}
# 측정값과 기록에는 문서의 전체 경로가 들어 있습니다. 저장소에 넣기 전에 가립니다.
MDR_CHECK_ALLOW_NO_TAILSCALE=1 scripts/check-private.py --redact "$out" || result=1
exit $result
