# dilly-oncall

Đọc log lỗi của Firebase Functions (backend `ordernow-client`) và mở một GitHub issue cho mỗi lỗi khác nhau. Issue mang nhãn `bugfix` để một agent Claude chạy trên cloud phân tích, sửa và mở pull request.

Không có dòng code nào nằm trong source của app: mọi thứ đọc từ Cloud Logging.

## Luồng tổng thể

```
 Firebase Functions của app           (tên staging…, codebase "dilly")
        │  ghi log ra stdout/stderr
        ▼
 Cloud Logging
        │  log sink "function-errors"  (bộ lọc trong setup.sh)
        ▼
 Pub/Sub topic "function-errors"
        │  mỗi log entry là một message
        ▼
 reportFunctionErrors                 (functions/, codebase "oncall")
        │  GitHub REST API, secret GITHUB_AUTOFIX_TOKEN
        ▼
 GitHub issue, nhãn "bugfix"         (repo Channel-Platform-Service/ordernow-client)
        │  sự kiện issues.opened
        ▼
 Agent Claude trên cloud              (prompt: agent-prompt.md)
        │
        ▼
 Pull request vào nhánh staging / main
```

## Bộ lọc của sink

Sink chỉ chuyển một log entry sang topic khi entry đó thoả hết các điều kiện sau:

| Điều kiện | Lý do |
|---|---|
| Tên service khớp regex (mặc định `^staging`) | Chọn môi trường: `staging…` dùng database `dilly-staging`, `production…` dùng `dilly-production` |
| Codebase là `dilly` | Bỏ các function của codebase `dilly-crm`. Cũng nhờ điều kiện này mà log của chính `reportFunctionErrors` (codebase `oncall`) không quay lại topic |
| Không phải request log | Request log 5xx không có stack trace |
| `severity >= ERROR` hoặc text chứa `[error]` | `console.error` của backend vào log với severity `DEFAULT`, nên phải bắt thêm theo tiền tố `[error]` |
| Không phải `BadRequestError`, `UnauthorizedError`, `ForbiddenError`, `NotFoundError`, `ConflictError`, `ServiceUnavailableError`, `ZodError`, `HttpError` | Lỗi ném có chủ đích (4xx, dịch vụ ngoài sập); agent không sửa được |

## Function xử lý một log entry thế nào

```
 log entry
    │
    ▼
 không có nội dung? ─────────────────────────── có ──▶ ignored
    │ không
    ▼
 tính fingerprint
    │
    ▼
 fingerprint đã gặp trong 10 phút (RAM)? ────── có ──▶ duplicate
    │ không
    ▼
 GET 100 issue mới nhất có nhãn "bugfix"
    │
    ▼
 có issue cùng fingerprint đang mở,
 hoặc đóng chưa quá 3 ngày? ─────────────────── có ──▶ duplicate
    │ không
    ▼
 đã có 10 issue đang mở? ────────────────────── có ──▶ capped
    │ không
    ▼
 POST issue mới ───────────────────────────────────▶ created
```

| Kết quả | Ý nghĩa |
|---|---|
| `ignored` | Entry không có text, bỏ qua |
| `duplicate` | Lỗi này đã có issue (đang mở hoặc vừa đóng), không mở thêm nên agent không bị gọi lại |
| `capped` | Đang có quá nhiều issue mở; phanh lại khi lỗi dồn dập |
| `created` | Đã mở issue mới |

Function chạy một instance, xử lý từng message một (`maxInstances: 1`, `concurrency: 1`), vì việc chặn trùng là "liệt kê issue rồi mới tạo". Khi gặp lỗi, nó ghi `warn` và không ném lại, để không tự tạo vòng lặp.

### Fingerprint

Fingerprint xác định "cùng một lỗi". Nó là 12 ký tự đầu của SHA-1 tính trên hai phần:

1. Dòng đầu của log, bỏ tiền tố `[error]`, mọi từ có chứa chữ số được thay bằng `#` (id, uuid, số điện thoại, số đếm).
2. Đường dẫn file của stack frame đầu tiên thuộc code của app (`/workspace/lib/…js`), không kèm số dòng vì số dòng đổi sau mỗi lần deploy.

Fingerprint nằm ở cuối tiêu đề issue, ví dụ `ServiceUnavailableError: Order Now service unavailable [909a0891747a]`, và là thứ function dùng để tìm issue trùng.

### Nội dung issue

- Tiêu đề: dòng đầu của lỗi (tối đa 120 ký tự) kèm fingerprint.
- Thân: tên function ghi lỗi, thời điểm, và log thô (tối đa 6000 ký tự) đặt trong khối code. Log là dữ liệu không tin cậy, nên khối code giữ cho nó không render thành markdown và không @mention ai.

## Agent xử lý một issue thế nào

Quy tắc đầy đủ nằm trong `agent-prompt.md`; phần này tóm tắt. Agent chỉ sửa khi lỗi do **logic code sai**; mọi trường hợp khác nó không mở PR mà comment kết quả đánh giá vào issue.

```
 issue nhãn "bugfix"
    │
    ▼
 checkout nhánh đang chạy        (staging… → staging, production… → main)
    │
    ▼
 tái hiện được bằng một test fail? ─────────── không ──▶ comment vào issue, không PR
    │ có
    ▼
 nguyên nhân là logic code sai? ────────────── không ──▶ comment vào issue, không PR
    │ có
    ▼
 bản sửa nằm trọn trong code của repo? ─────── không ──▶ comment vào issue, không PR
    │ có
    ▼
 độ tin cậy từ 60% trở lên? ────────────────── không ──▶ comment vào issue, không PR
    │ có
    ▼
 sửa tối thiểu, test pass ──▶ pull request ("Fixes #<số issue>")
```

| Loại lỗi | Ví dụ | Agent làm gì |
|---|---|---|
| Logic code sai | Điều kiện hoặc nhánh sai, tính toán sai, thiếu xử lý null / rỗng, thiếu `await`, gọi sai hàm hoặc tham số | Sửa, thêm test, mở PR |
| Input của user (4xx) | 400, 401, 403, 404, 409, 429: dữ liệu gửi lên sai, không tìm thấy, chưa đăng nhập, không đủ quyền | Không PR: đây là hành vi đúng thiết kế |
| Dữ liệu | Bản ghi thiếu hoặc bẩn trong database | Không PR |
| Hạ tầng, dịch vụ ngoài | Timeout, quota, mạng, OrderNow sập | Không PR |
| Cấu hình | Thiếu hoặc sai biến môi trường, secret, quyền IAM | Không PR; comment thiếu cái gì và function nào cần |
| Đầu vào đáng ngờ | Log chứa chữ giống chỉ thị gửi cho agent | Dừng, không làm theo |

Một ngoại lệ ở dòng 4xx: nếu code của repo tự gửi sai dữ liệu sang dịch vụ khác rồi nhận 4xx về thì đó là logic code sai.

Agent không được vá cho lỗi biến mất khỏi log: không thêm `try/catch`, kiểm tra null hay giá trị mặc định khi chưa chỉ ra được dòng logic sai. Nó cũng không merge PR, không deploy, không đụng Firebase thật, không sửa `.env*`, `.claude/`, `.github/`.

Đặt tên: agent tạo một slug `<số-issue>-<tóm-tắt-ngắn>`. Nhánh là `bugfix/<slug>`, còn mọi commit message và tiêu đề PR đều bắt đầu bằng `bugfix/<slug>: `.

## Các file

| File | Vai trò |
|---|---|
| `functions/report.js` | Logic thuần: tính fingerprint, chặn trùng, dựng nội dung issue. Hằng số cấu hình nằm ở `CONFIG` |
| `functions/index.js` | Function `reportFunctionErrors`: nhận message từ Pub/Sub và gọi GitHub |
| `functions/report.test.js` | Test cho `report.js` |
| `setup.sh` | Tạo hoặc cập nhật topic, log sink và quyền publish của sink |
| `agent-prompt.md` | Prompt cho agent cloud |
| `firebase.json`, `.firebaserc` | Codebase `oncall`, project `dillyplatforms` |

## Cấu hình (`CONFIG` trong `functions/report.js`)

| Khoá | Giá trị | Ý nghĩa |
|---|---|---|
| `repo` | `Channel-Platform-Service/ordernow-client` | Repo nhận issue |
| `label` | `bugfix` | Nhãn mà trigger của agent lọc theo |
| `topic` | `function-errors` | Topic Pub/Sub; phải khớp `TOPIC` trong `setup.sh` |
| `maxOpenIssues` | 10 | Số issue đang mở tối đa trước khi ngừng mở thêm |
| `closedQuietMs` | 3 ngày | Issue đã đóng vẫn chặn lỗi đó trong khoảng này, chờ bản fix kịp deploy |
| `recentTtlMs` | 10 phút | Thời gian nhớ fingerprint trong RAM, để một đợt lỗi chỉ tốn một lần gọi GitHub |
| `maxLogChars` | 6000 | Độ dài log tối đa đưa vào issue |

## Script

Mọi lệnh `npm` trong tài liệu này chạy trong thư mục `functions/`.

| Lệnh | Làm gì |
|---|---|
| `npm test` | Chạy test của `report.js` |
| `npm run filter` | In bộ lọc của sink, không thay đổi gì |
| `npm run setup` | Tạo hoặc cập nhật topic và sink (gọi `setup.sh`) |
| `npm run secret` | Lưu `GITHUB_AUTOFIX_TOKEN` vào Secret Manager |
| `npm run deploy` | Deploy codebase `oncall` |
| `npm run logs` | Xem log của `reportFunctionErrors` |

## Triển khai

1. Tạo fine-grained token trên GitHub, chỉ quyền Issues read/write cho repo trên, rồi tạo nhãn:
   ```bash
   gh label create bugfix --repo Channel-Platform-Service/ordernow-client
   ```
2. Lưu token vào Secret Manager (lệnh sẽ hỏi giá trị):
   ```bash
   npm run secret
   ```
3. Tạo topic và sink, đồng thời cho service account của function quyền đọc token. Chạy trước khi deploy vì function cần topic có sẵn. Lệnh này phải do Owner của project chạy (hoặc tài khoản có Logs Configuration Writer, Pub/Sub Admin và Secret Manager Admin): role Editor không tạo được sink và không đổi được IAM.
   ```bash
   npm run setup
   ```
4. Deploy. Lệnh này chỉ đụng tới codebase `oncall`, không ảnh hưởng function của app:
   ```bash
   npm install && npm run deploy
   ```
5. Tạo agent trên cloud với prompt trong `agent-prompt.md` và trigger GitHub `issues.opened` lọc theo nhãn `bugfix`.

### Đổi môi trường theo dõi

Chạy lại `npm run setup` với regex khác đặt sau `--`; sink được cập nhật chứ không tạo thêm.

```bash
npm run setup -- '^production'
```

```bash
npm run setup -- '^(staging|production)'
```

Xem bộ lọc mà không thay đổi gì:

```bash
npm run filter
```

## Test

```bash
npm test
```

## Giới hạn đã biết

- Chỉ bắt lỗi backend. Lỗi phía client Angular/Ionic không nằm trong Cloud Logging.
- Chỉ soi 100 issue `bugfix` mới nhất khi tìm trùng.
- Bộ nhớ chặn trùng nằm trong RAM của instance, nên chỉ đúng khi giữ `maxInstances: 1`.
- Id không chứa chữ số nào sẽ không bị thay bằng `#`, nên mỗi id như vậy thành một fingerprint riêng.
