# Tiến độ Cotlet local

[Kế hoạch và tiêu chí nghiệm thu](M5-PLAN.md) · Chỉ đánh dấu phần đã thực hiện.

## M1 · Ollama độc lập
- [x] Client Swift, endpoint local và remote tùy chọn
- [x] Viết test phản hồi, lỗi và bảo vệ endpoint
- [x] Công cụ thử tiếng Việt dùng chung client
- [ ] Chạy swift test và thử model thật trên M5

## M2 · Engine
- [x] Tách EngineHost và ClaudeHost, giữ cấu hình CLI và resume
- [x] OllamaHost streaming, hủy và hàng đợi
- [x] Settings, chọn endpoint và xác nhận remote
- [ ] Kiểm thử hồi quy trên Mac

## M3 · Session
- [x] Migration v5, backup, import transcript
- [x] Dựng context, đổi engine, resume
- [ ] Kiểm tra restart, trùng tin và rollback

## M4 · Job
- [x] Queue bền vững, ưu tiên chat, phục hồi
- [x] Summary local độc lập, giữ chat khi đổi ngày
- [x] Phân tích họp theo đoạn kèm dẫn chứng
- [ ] Thử timeout, restart và họp dài

## M5 · Skills và MCP
- [x] Chọn skill, schema, thực thi tool đọc
- [x] Kiểm quyền, xác thực hạn và chống ghi trùng
- [ ] Thử lỗi công cụ và dữ liệu gây nhiễu

## M6 · Đánh giá
- [x] qwen3:30b đã nạp, 32768. Tóm tắt đúng trong 13,95 s, 977 token, 85,68 token/s. Hai tool giả đạt, lịch 1,57 s và công việc 3,60 s.
- [x] Instruct 32K · `LocalModelEvaluationTests` đạt 4/4 tình huống trong 3,147 s. Đúng ngày lịch, done, active và nhắc 09:00 +07:00. Chỉ kiểm tra tên và tham số, chưa thực thi MCP.
- [ ] Chạy đối chiếu `DESKBUDDY_EVAL_MODEL=qwen3:30b swift test --filter LocalModelEvaluationTests` với cả ba skill bật.
- [x] M5 Pro 48 GB, qwen3:30b, 32768, 100% GPU, 20 GB. Một lượt tóm tắt mất 15,75 s gồm 5,69 s nạp và 9,92 s sinh 842 token (84,90 token/s).
- [x] Thêm probe chọn công cụ giả, không gọi MCP. Tag qwen3 có hậu tố -instruct dùng prompt gốc.
- [x] Instruct 32K trên M5, trước khi sửa prompt. Lạnh 6,63 s, nóng 0,70 s. Hai tool giả PASS, lịch 0,26 s và task 0,25 s. Cả hai lượt đều suy diễn Lan đã gửi.
- [x] Mặc định local Instruct, Thinking chọn riêng, nạp trước khi vào chế độ local, giữ 30 phút. Claude cố định vẫn giữ nguyên.
- [x] Probe Instruct sau sửa lần 1 mất 2,15 s, 169 token, 85,07 token/s. Hai tool giả PASS. Không còn nói Lan đã gửi nhưng thêm ý xác nhận hoàn thành và lặp hướng dẫn.
- [ ] Chạy lại `./scripts/probe-ollama.sh qwen3:30b-instruct 32768 --tools` sau sửa lần 2. Kiểm tra đúng ba dòng, chỉ ngày phát hành chưa chốt.
- [ ] Kiểm tra chat thật với một task active và một skipped, chỉ đếm active khi hỏi việc chưa hoàn thành.
- [x] Chuẩn bị 25 tình huống và đáp án
- [ ] So 14B và 30B trên M5, ghi số đo
- [ ] Duyệt model mặc định và thử quay về Claude

## M7 · Chọn model theo tác vụ
- [x] ModelRouter và thứ tự ưu tiên theo lượt, skill, mặc định
- [x] Model Settings, Auto, model cố định và trạng thái provider
- [x] Tách phiên cloud, xem trước dữ liệu, hủy gửi và bảo vệ dữ liệu local
- [x] Lưu model theo lượt, badge và cấu hình riêng cho job nền
- [ ] Kiểm thử Qwen → Opus → Qwen, mất mạng, khôi phục và tắt Auto
- [ ] Tùy chọn Codex sau khi có adapter và kiểm thử

## M8 · Skill Manager
- [x] Đọc metadata, kiểm quyền, bật/tắt và chọn model theo skill
- [x] Skill đầu tư với Opus, nguồn và ngày dữ liệu, kiểm tra trường hợp thiếu báo cáo
- [x] Đánh giá nguồn MCP tài chính chỉ đọc và quyền truy cập
- [ ] Kiểm thử M8 trên Mac với báo cáo cũ, thiếu nguồn, từ chối cloud và tệp nhiễu ([hướng dẫn](M8-SKILLS.md))

## M8.1 · Trace và kiểm thử trước khi đổi agent
- [x] Cửa sổ Trace local cập nhật trực tiếp, giữ 100 lượt gần nhất trong RAM và cho phép chat khi đang mở. Chẩn đoán → Hiện menu Developer → Developer → Trace local.
- [x] Giữ bộ 4 câu lọc trước và thêm 8 câu với cả ba tool, không chạy MCP hoặc ghi task.
- [x] M8.1 trước sửa prompt, Instruct 32K. Router 4/4 trong 2,740 s. Full 7/8 trong 7,972 s. Đúng cả 6 ca cần tool và lời chào. Khi chưa chọn giờ, model đề xuất tool ngoài dự kiến. Test không chạy MCP.
- [x] b6cea7c · Router 4/4, Full 6/8. Hai ca đọc task (done và active hỏi gián tiếp) trả ambiguous. Hai ca không cần tool đạt điều kiện có chữ và không có tool. Chưa xác định kiểu phản hồi của hai ca lỗi.
- [x] A/B trên M5, seed 42. Full 7/8 (5,199 s), ReadPolicy 7/8 (4,548 s). Cả hai trả textOnly cho “Mình còn những gì chưa xử lý?” (289 và 283 ký tự). Chưa biết nội dung. Giữ prompt hiện tại và giữ tiêu chí gọi list_tasks(active).
- [ ] Khi cần xem câu trả lời textOnly của ca giả lập, thêm `DESKBUDDY_EVAL_PREVIEW=1` trước lệnh. So sánh cùng lần chạy bằng `DESKBUDDY_COMPARE_POLICY=1 DESKBUDDY_EVAL_MODEL=qwen3:30b-instruct swift test --filter LocalModelEvaluationTests.testFullCatalog`. Kiểm tra cả testFullCatalog và testFullCatalogReadPolicy. Cùng 8 ca, seed 42 và giờ tham chiếu, B bổ sung chỉ dẫn đọc. Chấm riêng từng nhóm. Các lần chạy trước chưa cố định seed.
- [ ] Sau sửa prompt, chạy `swift test --filter LocalTurnTraceTests`. Bật ba skill rồi chạy `DESKBUDDY_EVAL_MODEL=qwen3:30b-instruct swift test --filter LocalModelEvaluationTests`. Ghi riêng kết quả từng nhóm. Hai ca không gọi tool chỉ xác nhận có văn bản và không gọi tool, chưa chấm nội dung.
- [ ] So sánh trace khi hỏi “Tôi còn task nào chưa hoàn thành?” và “Mình còn những gì chưa xử lý?”. Kiểm tra tool được phép, app hay model chọn, status đề xuất và sau kiểm tra, số dòng từng trạng thái và bước tổng hợp. Nếu thiếu tool thì kiểm tra router trước. Dùng dữ liệu giả.

## M8.2 · MCP Manager và Tool Registry
- [x] Khám phá stdio theo yêu cầu, phân trang tools/list, giữ schema trong RAM theo cặp server và tool. Không mở quyền gọi extension.
- [x] Dùng chung kết nối stdio cho DeskBuddyMCP với cơ chế xác nhận ghi hiện tại. Mỗi phiên đóng sau thao tác.
- [x] Viết test khung JSON-RPC, phân trang, trùng tên, cấu hình và khám phá binary đã build.
- [ ] Trên Mac chạy `swift build --product DeskBuddyMCP && swift test --filter MCPManagerTests`. Kiểm tra testBuiltServerDiscovery có chạy hay bị skip.
- [ ] Build app. Chẩn đoán → Hiện menu Developer → Developer → Kiểm tra MCP. Chọn deskbuddy, xác nhận có list_tasks, get_saved_calendar, add_task. Chat local vẫn chỉ được dùng ba tool cũ.
- [x] MyFin trên Mac đã trả 23 tool qua tools/list, gồm finance_overview. Chưa thực thi tool tài chính.
- [ ] Thử lại xem việc đang mở và hủy tạo nhắc việc. Không gọi tool khi hủy. HTTP và phiên kết nối lâu dài chưa triển khai.

## M8.3 · Agent Loop
- [x] Chat gõ trực tiếp trên Ollama nhận bộ tool local đang bật. Giữ gợi ý chọn model và kiểm tra quyền của router. Bỏ inventoryCall, taskFilter và danh sách câu hỏi để ép status.
- [x] Nhận câu trả lời văn bản, nhiều lượt đọc liên tiếp hoặc theo nhóm. Dừng nếu lặp tool cùng tham số, quá ba lượt đọc hoặc vượt giới hạn dữ liệu. Không cho ghi sau đọc.
- [x] Viết LocalAgentLoopTests với phản hồi giả, không gọi Ollama và không ghi vào MCP.
- [ ] Chạy `swift test --filter 'LocalAgent|LocalTurnTrace|ModelRouter|SkillCatalog|MCPManager'`, kiểm tra cả test bị skip. Thử lại Full Catalog với model thật. Bộ Router trong LocalModelEvaluationTests chỉ để so với cách lọc cũ.
- [ ] Build app, chọn Chỉ local. Thử chào, hỏi thiếu giờ, xem task và lịch cùng lượt, kiểm tra trace. Không dùng lịch sử thay cho dữ liệu hiện tại. Thử hủy nhắc tại hộp thoại. Đối chiếu active với skipped và hỏi riêng tất cả trạng thái.

## M8.4 · Quyền theo skill
- [x] Skill nhiều tool @brief, chỉ đọc việc đang mở và lịch đã lưu hôm nay. Kiểm tra quyền của từng nguồn lúc định tuyến và trước khi đọc.
- [x] Đã thấy đủ hai tool trên Mac. Lượt chat thường ẩn nhãn MCP trống. Lỗi ở bước sau không đổi tool đã đọc thành lỗi.
- [ ] Chạy `swift test --filter 'SkillPermissionTests|LocalAgentLoopTests|ModelRouterTests|SkillCatalogTests'`. Build lại và thử @brief. Xác nhận 2 tool, tắt Lịch đã lưu rồi thử lại, phải bị chặn. Bật lại sau khi thử.

## M8.5 · MyFin chỉ đọc
- [x] @myfin mở số dư theo sổ riêng sau khi duyệt finance_overview.
- [ ] Mac · swift test --filter MyFinTests, thử Hủy và Xem số dư, kiểm tra lịch sử không chứa số tiền.
- [x] Người dùng xác nhận @myfin chạy trên Mac. Đã nối đề xuất từ Qwen vào cùng bước duyệt.
- [x] Chặn câu trả lời văn bản trong luồng tra số dư, thêm test mô phỏng số tiền bịa.
- [ ] Đánh giá chọn tool từ câu hỏi tự nhiên.
- [x] M5 · MyFinTests.testLiveCardCorrections đã qua bốn tình huống phân loại trong 2,85 giây trước M8.6.

## M8.6 · Ngữ cảnh hội thoại local
- [x] Dùng chung một lần phân loại cho ý định và nhận biết câu hỏi tiếp nối. Giới hạn đầu vào phân loại ở 240 ký tự câu hỏi cũ và nhãn chủ đề.
- [x] Chọn tối đa ba lượt cùng chủ đề để trả lời. Ghi phạm vi trên route, hiện trong Trace local và loại lượt lỗi, tệp, số dư riêng cùng lịch sử cloud.
- [x] Chat thường dùng tên đã đặt cho trợ lý và trả lời ngắn gọn theo giọng người dùng.
- [ ] M5 · Chạy `DESKBUDDY_EVAL_MODEL=qwen3:30b-instruct swift test --filter 'FollowUpTests|ConversationTests|MyFinTests.testLiveCardCorrections|AutoClassifierTests'`. Xem trace khi hỏi lịch thứ hai, nối tiếp thứ ba rồi đổi chủ đề. Kiểm tra lại sau khi mở lại app.
## M8.7 · Vòng đời Ollama
- [x] Ba chế độ giữ model 5, 15 và 30 phút trong Cài đặt. Chỉ nạp trước ở loopback, tránh nạp trùng và bỏ qua nếu đã có model trong RAM.
- [x] Ghi thời gian nạp trước và load_duration của classifier trong brain.log.
- [ ] Mac · swift test --filter 'OllamaLifetimeTests|OllamaClientTests'. Kiểm tra ollama ps trước và sau khi mở chat ở mỗi chế độ, so sánh lượt lạnh và nóng.

## M8.8 · MyFin ghi có xác nhận
- [x] Thêm nhãn myfinWrite, lấy đúng các tool ghi đã kết nối, giữ quyền duyệt trong chat cho từng lệnh.
- [x] Đối chiếu phản hồi cho 8 tool. Thêm test giả lập duyệt, hủy, lỗi, mất phản hồi và sai số tiền.
- [ ] M5 · Chạy `DESKBUDDY_EVAL_MODEL=qwen3:30b-instruct swift test --filter 'MyFinWriteTests|ChatApprovalTests|AutoClassifierTests'`. Test live chỉ phân loại.
- [ ] UI · Yêu cầu ghi khoản chi thử, kiểm tra số tiền và bấm Hủy. Chỉ thử xác nhận ghi trên sổ thử nghiệm.

## M9 · Phản hồi và dữ liệu
- [x] Ghi hai lỗi phân loại trên M5 lúc 23:45 vào M5-EVALUATION.md, giữ nguyên testLiveIntent.
- [ ] Đánh giá lại hai tình huống trên nhiều cách diễn đạt trước khi thay đổi bộ phân loại.
- [ ] Đánh giá, sửa, chọn lưu, duyệt và xóa mẫu
- [ ] Lọc dữ liệu nhạy cảm, kiểm tra quyền sử dụng, xuất JSONL và tách tập đánh giá

## M10 · MLX và fine-tuning
- [ ] Thêm MLX-LM, đo model gốc và thử LoRA trên model nhỏ
- [ ] Đánh giá khả năng train 30B trên M5 Pro 48 GB
- [ ] So sánh chất lượng, duyệt adapter và kiểm tra rollback

## Nhật ký kiểm thử theo mốc

### Kiểm tra M1 trên macOS 14+ với Xcode 16+

Đã kiểm tra cú pháp shell và diff. Workspace Linux thiếu Swift. Chưa biên dịch, chạy XCTest hay đo model thật. Client chưa nối UI.

Từ thư mục gốc, khi Ollama đang chạy và đã có model trên máy:

```sh
swift test
./scripts/probe-ollama.sh qwen3:14b 8192
```

Kỳ vọng Lan gửi báo cáo thứ Sáu, ngày phát hành chưa chốt. Ghi tổng thời gian, token/s nếu có, memory pressure và swap. Thử lại khi tắt Ollama để kiểm tra báo lỗi, mã thoát khác 0. Lỗi notFound có thể do thiếu model hoặc sai endpoint.

### Kiểm tra M2 trên Mac

Đã kiểm tra cú pháp Swift bằng Tree-sitter, chưa type-check hoặc chạy XCTest. Đã viết EngineHostTests cho NDJSON, thứ tự lượt, hủy, delta đến muộn và Claude qua process giả. M2 chỉ thử Ollama trong cửa sổ riêng, mỗi lượt độc lập. Claude vẫn nhận các tin từ chat chính và scheduler.

1. Chạy swift test, build app. Gửi tin cho Claude, đổi model, mở lại app và kiểm tra resume, ảnh, MCP và quyền như trước.
2. Trong Cài đặt → Thử Ollama…, giữ 127.0.0.1 và model đã tải. Bấm Thử kết nối. Kiểm tra chữ tiếng Việt đến dần.
3. Gửi ba câu liên tiếp, hủy câu đầu, kiểm tra hai câu sau đúng thứ tự. Dừng tất cả và đóng cửa sổ giữa lượt, mở lại không còn nội dung cũ.
4. Thử model không tồn tại, server tắt và URL khác máy. Hủy xác nhận phải không gửi gì. Không thử với dữ liệu thật.
5. Kiểm tra lại badge, lịch sử, daily summary trên Mac. Chưa chuyển chat chính sang Ollama cho đến khi app quản lý context và tool.

### Kiểm tra M3 trên M5 Pro

Đã chạy SQL trích từ MeetingStore với SQLite trong DB tạm (WAL, backup, rollback khi trùng bảng, phát lại, mở lại, thứ tự và xóa liên kết). Đã kiểm tra cú pháp Swift. Chưa chạy XCTest, build hay inference thật. Cửa sổ thử M2 vẫn độc lập. Để thử M3 dùng menu model của **chat chính**.

1. Chạy swift test rồi ./scripts/build-app.sh. Kiểm tra lịch sử Claude cũ xuất hiện một lần. Với DB v4, kiểm tra bản sao inbox-before-v5-*.db cạnh inbox.db, chỉ chủ sở hữu đọc/ghi.
2. Đảm bảo Ollama đang chạy tại 127.0.0.1:11434 và ollama list có qwen3:30b. Bấm badge model → Ollama · Qwen3 30B (local). Đọc cảnh báo trước khi chuyển.
3. Nhập “Mã dự án thử là MÂY-27”, đợi xong, mở lại app và hỏi “Mã vừa rồi là gì?”. Kiểm tra đúng thứ tự, không lặp. Hủy giữa lượt và thử lại khi server tắt. Không có fallback sang Claude.
4. Trong local, kiểm tra nhắc đã lưu vẫn hiện. Tác vụ MCP, extension và tự tóm tắt họp chưa chạy. Chuyển về Claude bằng tay, xác nhận resume đúng phiên. Nội dung local không tự chép vào prompt Claude.
5. Kiểm tra Xóa trên hội thoại giả. Xóa local bỏ lịch sử SQLite hiện tại, không xóa JSONL Claude. Để kiểm tra migration lỗi, dùng ConversationTests với DB tạm, không chỉnh DB thật.

### M4 · Kiểm tra background trên Mac

- Đã chạy SQL SQLite cho trùng khóa, khôi phục trạng thái running, backoff, giới hạn ba lần, retry thủ công, hoàn tất. Tree-sitter đọc được mã Swift. Chưa chạy XCTest hay Ollama thật.
- Chọn local, kết thúc họp có phụ đề. Kiểm tra ~/.deskbuddy/meetings/<id>_summary.md có dẫn chứng. Thử chat giữa các đoạn, đóng rồi mở lại app khi đang tóm tắt. Job sẽ chạy lại từ đầu.
- Dừng Ollama, kiểm tra lịch sử còn nguyên và dùng Cài đặt → Thử lại tóm tắt local bị lỗi sau ba lần. Qua ngày mới kiểm tra ~/.deskbuddy/daily/YYYY-MM-DD-local.md cho ngày hôm qua nếu có lượt local đã lưu.

### M5 · Phạm vi và kiểm chứng

- Đã nối ba skill đóng gói cho chat chính local. Model đề xuất một tool mỗi lượt. App chỉ chạy tool thuộc nhóm được chọn. Chỉ ghi khi duyệt. Cửa sổ thử M2 vẫn không dùng tool.
- SQL trong DB tạm đã qua tình huống commit thành công nhưng mất phản hồi, gọi lại cùng mã không tạo trùng và không mở lại task đã xong. Đã đối chiếu tên các skill với server.
- Đã viết LocalAgentTests. Chưa chạy Swift, Ollama hay MCP thật trên Mac. Các bước M3 ghi tạm dừng MCP và M4 trong phần lịch sử đã được thay bằng [25 ca kiểm tra hiện tại](M5-EVALUATION.md).

### M7 · Thử đổi model cho từng lượt

Cài đặt → Model của bộ não → Auto. Kiểm tra Ollama và ba mục ánh xạ Auto trong cùng menu. Việc nâng cấp không tự bật Auto. Chỉ local chặn cả chỉ định cloud. Codex chưa có adapter. Đã kiểm tra cú pháp, chưa build hoặc chạy XCTest trong môi trường Linux.

1. Dùng dữ liệu giả. Hỏi lịch hôm nay, sau đó “Phân tích cổ phiếu FPT”. Kiểm tra preview chỉ có câu hỏi đầu tư, không chứa lịch. Hủy phải giữ bản nháp. Duyệt để thử Opus. Hỏi “Mai nhắc tôi lúc 9h” và kiểm tra Qwen hoạt động lại. Không cần duyệt tạo task để kiểm tra router.
2. Thử @local, @sonnet và @opus ở đầu tin. Thử chuyển sang Chỉ local, yêu cầu @opus và xác nhận bị chặn. Thử dừng Ollama và kiểm tra không tự chuyển cloud. Dùng CLI không có quyền Opus để kiểm tra báo lỗi.
3. Mở lại app, bấm nhãn câu trả lời để kiểm tra lý do chọn model. Xác nhận job họp trong Auto vẫn xử lý local. Chuyển về model cố định và kiểm tra ánh xạ Auto không thay đổi.
4. Khi tải Ollama lâu, chạy python3 scripts/watch-ollama.py ở tab Terminal khác. Script đọc file tạm của mọi lớp, không gửi yêu cầu tải. % là của từng lớp, không phải toàn model. Dùng ollama list để xác nhận đã cài.

## Phân loại và MCP local
- [x] Dùng model phân loại, nhận nhãn sửa từ cloud sau duyệt và gợi ý cho câu trùng.
- [x] Khám phá MCP stdio cho lượt local trong cả Auto và chế độ local cố định.
- [x] Mac · DESKBUDDY_EVAL_MODEL=qwen3:30b-instruct swift test --filter AutoClassifierTests
- [ ] Thử chat thứ Sáu, thị trường tuần trước, kiểm tra tool và mốc thời gian nguồn. Thử từ chối fallback, kiểm tra Local Only.

- [x] Thêm xếp hạng tool local, cache và mở rộng danh sách khi thiếu.
- [ ] Mac · Sau build app, chạy `DESKBUDDY_BENCH_MCP="$PWD/DeskBuddy.app/Contents/MacOS/DeskBuddyMCP" swift test --filter ToolShortlistTests`. So sánh thời gian ranking, số byte, thời gian chọn và tên tool ở full/short. Chỉ discovery và inference, không thực thi đề xuất.

### Benchmark trên M5 · 13/12
- [x] 27 tool DeskBuddy + 23 MyFin, 49 khả dụng. Teams full 8,83 s, short 1,41 s nhưng chọn nhầm lịch 2/2. Market full 8,94 s, short 1,86 s. Chỉ đo đề xuất đầu tiên. Phân nhóm lần đầu tốn thêm 1,89–2,00 s.
- [ ] Đo lại sau khi đổi sang tên tool, kiểm tra nguồn đầu tiên, và kiểm tra tổng hợp hai nguồn MyFin với dữ liệu giả.

### M5 Pro · lượt đo 13:17
- [x] Teams chọn read_teams_today 2/2 với 6 tool, trung bình 1,46 s so với 9,00 s. Market chọn get_market_snapshot 2/2 với 8 tool, 2,22 s so với 9,19 s. Lần phân nhóm đầu tốn thêm 1,99 s và 2,85 s.
- [x] Sửa trình xử lý để nhận nhóm tool đọc độc lập. Thêm kiểm thử hai nguồn, trùng lệnh và nhóm có thao tác ghi.
- [x] ToolShortlistTests/testMarketFollowup trên M5 pass sau sửa, 6,160 s với Qwen thật và hai nguồn giả. Số đo trên chỉ gồm bước chọn nguồn đầu tiên.

### Auto · đầu tư qua Claude
- [x] Cho Claude gọi trực tiếp bốn tool thị trường qua tiến trình MCP riêng sau khi duyệt. Không dùng Qwen tổng hợp trung gian.
- [x] Mac · Đã kiểm tra MarketBridgeTests và AutoClassifierTests ở hai lượt riêng. Bài kiểm tra kết nối chỉ đọc tools/list, không gọi Claude.
- [ ] Kiểm tra Auto với câu hỏi chọn mã, duyệt cloud và xác nhận tên tool thực thi trên UI. Thử hủy, Local Only và lượt có tệp.

- [x] Mac 13:33 · MarketBridgeTests 4/4, gồm discovery thật 1,278 s. Chưa gọi Claude.
- [x] Mac 13:37 · AutoClassifierTests 6/6. Qwen phân loại đúng 8/8 câu trong 2,487 s (trung bình 311 ms/câu), gồm câu hỏi tổng kết thị trường kèm chọn mã. Chưa tính thời gian MCP và sinh câu trả lời.
- [x] Mac 14:06 · MarketDateTests 3/3. Người dùng xác nhận Auto đã chọn Opus và trả lời được câu hỏi chọn mã.
- [x] Bổ sung phân loại meetingReview, lọc đầu việc theo ngày họp trong SQLite và trình bày bản ghi MCP trực tiếp khi có cả lịch và đầu việc. Đã kiểm tra biên ngày giờ Việt Nam bằng dữ liệu giả.
- [ ] M5 · Kiểm tra Qwen chọn lịch tuần sau và đầu việc tuần vừa rồi trong cùng một lượt. Đo thời gian xử lý trong Trace local.
- [x] Hiện tin tạm khi nhấn Enter, giữ bản nháp mới khi phân loại. Bỏ lần gửi lại toàn bộ schema chỉ vì model trả lời bằng chữ. Trace ghi nhóm yêu cầu và lý do mở rộng.
- [ ] M5 · Đo lại câu hỏi về tốc độ trả lời. Kiểm tra nhập tiếp khi đang phân loại và hủy duyệt cloud. Mốc cũ 1.755 ms với 8 tool rồi 9.280 ms với 49 tool.
- [x] Số dư · Phân biệt dư nợ thẻ cá nhân với mã chứng khoán, lọc tài khoản trong app sau khi duyệt đọc sổ.
- [ ] M5 · Chạy MyFinTests.testLiveCardCorrections với Qwen và thử lại câu hỏi dư nợ trên UI.
- [x] Chuyển bốn hộp thoại duyệt từng lượt thành thẻ trong chat. Thêm test hủy và duyệt một lần.
- [ ] Mac · Chạy ChatApprovalTests và ModelRouterTests, kiểm tra duyệt/hủy MyFin, cloud, tạo nhắc việc và tool cần quyền ngay trên ô nhập.
- [ ] M8.6 · Mac 23:27 chạy 14 test, 3 lỗi ở phản hồi về độ trễ, viết lại câu trả lời Teams và đọc bản sao v4. Đã bổ sung phân loại thao tác trong cùng lượt Qwen và xác minh bản sao trước migration. SQLite Linux đã kiểm tra bản sao độc lập và database chính. Chờ chạy lại nhóm test trên Mac.
- [x] M8.6 · Mac 23:35 qua ConversationTests 3/3 (gồm backup v4), FollowUpTests 4/4 và MyFinTests.testLiveCardCorrections.
- [ ] M8.6 · testLiveIntent còn hai câu sai ở lượt 23:35. Đã sửa ưu tiên nhãn chọn mã và phản hồi chat, thêm ca lời nhắc thật. Chạy lại AutoClassifierTests, FollowUpTests và MyFinTests.testLiveCardCorrections trên M5. Khi lỗi, đối chiếu operation, intent, picks và resolved.

## M9 · Chọn skill và đánh giá agent
- [x] Dùng danh sách skill được cài và cấu hình MCP trong lượt chọn của Qwen. Tách hướng dẫn nghiệp vụ khỏi prompt xếp hạng chung.
- [x] Thêm bộ đánh giá 9 câu và chế độ xem đề xuất, không thực thi tool.
- [ ] M5 · Chạy ./scripts/eval-agent.sh --tools hai lần, kiểm tra lựa chọn, tham số và độ trễ. So sánh với ba lỗi lúc 23:58.
- [ ] Thử skill cài ngoài và xác nhận trên giao diện. Chưa đánh giá chất lượng trả lời sau khi gọi tool.
- [x] M5 00:21 · 8/9. Cả ba câu từng sai lúc 23:58 đã qua ở bước định tuyến. Câu tổng kết tuần chọn historicalMarket, chưa biết ngày thực tế.
- [x] Thêm khám phá symlink của Toolkit, mô tả nhiều dòng, chẩn đoán --verbose và báo lỗi đối số độc lập với lỗi skill.
- [ ] M5 · Đối chiếu danh sách Toolkit qua --list-skills --verbose và chạy lại 11 mẫu với --tools.
- [x] M5 · 0a880ad nhận 18 skill Claude, gồm 16 liên kết báo symlink OK, và mcp/myfin.
- [ ] Đo chọn skill với ./scripts/eval-agent.sh --toolkit. Chưa xác minh khả năng thực thi từng skill.

## M9 · Thực thi skill ngoài
- [x] M5 · 12/12 mẫu Toolkit chọn đúng route, lượt đầu 1.700 ms, trung bình 11 lượt còn lại 587 ms. Đây là kết quả trước bước chạy script.
- [x] Khám phá script của skill đang dùng, đề xuất qua Ollama, duyệt trong chat, kiểm tra tệp, chạy một lần và hiển thị stdout.
- [x] Thêm chế độ thử đầu cuối với skill tạm, kiểm tra riêng đoạn shell của mẫu và cú pháp Swift tại môi trường Linux.
- [ ] M5 · Chạy ./scripts/eval-agent.sh --smoke-script với Ollama. Thử ./scripts/eval-agent.sh --list-skills --verbose để đối chiếu script thực tế.
- [ ] M5 · Xem đề xuất qua ./scripts/eval-agent.sh --toolkit --tools. Kiểm tra thẻ duyệt, hủy và chạy skill tin cậy với dữ liệu mẫu.
- [ ] Đánh giá kết quả đầu ra từng loại tệp và quy trình có nhiều bước.
- [x] M5 00:37 · label-demo PASS, duyệt 1, chạy 1, hoàn tất 1. Danh sách 18 skill Claude chưa có script được phát hiện.
- [x] Hỗ trợ đường dẫn tools/ được ghi trong tài liệu skill và đếm số mẫu thực sự kiểm tra đề xuất.
- [ ] M5 · Kiểm tra --smoke-shared và --list-skills --verbose trên Toolkit thật sau thay đổi.
- [x] M5 · c71e061 nhận 3 script dùng chung cho 4 skill (arch-diagram, coordinator-pro, save-context, ui-mockup). 14 skill Claude còn lại chưa có script được phát hiện.
- [ ] M5 · --smoke-shared vào kiểm tra duyệt nhưng chưa chạy. Kiểm tra lại sau khi tách fixture, checks, approved và lý do từ chối.
- [x] M5 7801ac4 · Toolkit chọn đúng 12/12 route. Cả diagram và mockup chưa đề xuất lệnh, không có script thực thi.
- [x] Thêm đầu vào tài liệu tạm có duyệt, tách điểm đề xuất và định tuyến, cho phép xem phản hồi chữ trong đánh giá.
- [ ] Đo lại hai đề xuất bằng --toolkit --tools --show-reply và kiểm chứng tệp tạo ra trên Mac.
- [x] 695c2fa · 12/12 route và 0/2 đề xuất. Hai phản hồi là Mermaid và hỏi thêm yêu cầu UI. Tách các câu mở khỏi hai mẫu yêu cầu xuất PNG.
- [ ] M5 · Đo 14 route và 2 đề xuất xuất PNG. Chưa kiểm tra thực thi Toolkit thật.
- [x] M5 aebf487 · 14/14 route. Diagram đề xuất diagram-kit.sh với input.mmd sau 4.773 ms. Mockup lỗi Failure sau tổng 32.904 ms. Chưa chạy script và chưa có ảnh.
- [x] Bổ sung kiểm tra trình chạy, hỗ trợ tham số JSON dạng chuỗi, tách lỗi model và xác thực, lọc theo ID mẫu.
- [ ] M5 · Chạy ./scripts/eval-agent.sh --toolkit --tools --case mockup-render và đối chiếu stage, reason, tokens, raw_calls khi lỗi.
