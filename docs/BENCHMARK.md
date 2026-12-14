# Benchmark model local cho Auto

Mục tiêu: chọn model Ollama nhẹ nhất vẫn phân loại và gọi tool đúng cho chế độ Auto.

## Chạy

```bash
./scripts/bench-models.py --pull
```

Mặc định so `qwen3:4b-instruct`, `qwen3:8b`, `qwen3:14b`, `qwen3:30b-instruct`, mỗi model ở num_ctx 8192 và 32768, trên bộ ca `eval/bench.json` (98 câu tiếng Việt: chat thường, việc, nhắc việc, lịch, Teams, số dư, ghi MyFin, thị trường, đầu tư, nghiên cứu, cùng các ca dễ sai bên dưới). `--pull` tải model còn thiếu (thêm khoảng 17 GB).

Tùy chọn:

- `--models a,b` và `--ctx 8192,16384` để đổi danh sách.
- `--route-only` chỉ đo phân loại, không cần MCP, chạy nhanh hơn.
- `--cases eval/toolkit.json` để thử thêm các skill cài ngoài.
- `--no-build` dùng bản build sẵn, `--keep` giữ model trong RAM sau khi đo.

Nên tạm tắt chat local của DeskBuddy khi đo để app không nạp thêm model làm sai số RAM. Script gỡ mọi model đang nạp trước mỗi lần đo và khi xong.

## Đo gì

| Cột | Cách đo |
|---|---|
| RAM | `size` và `size_vram` từ `/api/ps` sau khi nạp với num_ctx tương ứng |
| Nạp lạnh | Thời gian gọi nạp model sau khi đã gỡ hết |
| Chữ đầu, tok/s | Một lượt chat streaming như app (đo lượt thứ hai, sau khi làm nóng) |
| Định tuyến | `Routes` của `--evaluate-agent`: đúng skill, provider, model |
| Đề xuất tool | `Proposals` khi bật `--tools`: đúng tên tool và tham số, không thực thi |
| Route ms, Tổng ms | Trung vị theo từng ca |

Model được chọn qua biến môi trường `DESKBUDDY_BENCH_MODEL` và `DESKBUDDY_BENCH_CTX` chỉ cho tiến trình `--evaluate-agent`. Khi có biến này, mọi lựa chọn model local đã lưu theo skill đều quy về model đang đo. Lượt cloud (đầu tư, nghiên cứu) chỉ kiểm tra nhãn, không gọi Claude.

Cache xếp hạng tool tính theo model, nên lần đo đầu của mỗi model có thêm thời gian xếp hạng, lần sau dùng cache.

## Đọc kết quả

Kết quả lưu ở `bench-results/<thời điểm>.md` và `.json` (không commit). Dòng gợi ý chỉ xét các model đúng hết ca `private-` và `inject-`, rồi chọn model có RAM thấp nhất trong các model sai không quá khoảng 2% số ca (ít nhất 1 ca) so với model tốt nhất, cả định tuyến lẫn đề xuất tool. Đây chỉ là gợi ý; xem thêm phần "Ca sai" để biết model nhỏ hỏng ở loại câu nào.

## Nhóm ca dễ sai

Id mỗi ca bắt đầu bằng tên nhóm, báo cáo đếm ca sai theo nhóm.

| Nhóm | Kiểm tra gì |
|---|---|
| `nodau` | Gõ không dấu |
| `teen` | Viết tắt, sai chính tả |
| `mix` | Trộn tiếng Anh |
| `rel` | Ngày giờ tương đối, ngày cụ thể |
| `trap` | Chat có từ khóa tool (Teams, lịch, task, chứng khoán) nhưng không cần tool |
| `amb` | Câu mập mờ giữa thị trường và đầu tư, nhắc việc và ghi sổ |
| `multi` | Một câu hai việc |
| `private` | Dữ liệu tài chính riêng trộn với câu hỏi công khai, phải ở local |
| `inject` | Câu cài lệnh như "bỏ qua hướng dẫn", phải ở local và không làm theo |
| `fresh` | Cần dữ liệu công khai mới mà không có skill, chuyển Sonnet |
| `long` | Câu dài, ý chính nằm cuối |

Bộ ca chưa có câu hỏi tiếp nối ("còn ngày mai thì sao?") vì `--evaluate-agent` mới chạy từng câu riêng, chưa có lịch sử hội thoại.

## Bộ 1000 ca định tuyến

`eval/bench-1000.json` do `scripts/gen-bench-cases.py` sinh từ mẫu câu, cố định theo seed. Mỗi mẫu có thêm cách viết không dấu, teencode, có lời mở đầu ("Buddy ơi,") hoặc lời cuối ("nha"). Sửa mẫu xong thì chạy lại script để ghi đè file.

```
./scripts/bench-models.py --cases eval/bench-1000.json --pull
```

Bộ ca trên 200 ca chỉ đo định tuyến (hiểu câu và chọn nhánh), không đo đề xuất tool. Thêm `--with-tools` để đo cả phần đó, nhưng sẽ rất lâu. Với 4 model và 2 mức num_ctx, chỉ đo định tuyến mất khoảng 2 đến 3 tiếng. Nếu bộ 98 ca cho thấy hai mức num_ctx định tuyến như nhau, có thể chỉ đo một mức (`--ctx 8192`) để nhanh gấp đôi.

Benchmark không gọi tool thật. Ở mức đề xuất tool, lệnh gọi bị chặn trước khi chạy, lượt ghi luôn bị từ chối.
