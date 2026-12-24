# Hướng dẫn sử dụng & khôi phục IL Timesheet (Owner Guide)

## 1. Cài đặt file IPA lên iPhone 16 Pro Max (Sideloading)
1. Lấy tệp unsigned ARM64 IPA tại `dist/ILTimesheet-unsigned.ipa` (tạo từ `scripts/build_unsigned_ipa.sh`).
2. Dùng công cụ ký & cài đặt bạn chọn (ví dụ: **Sideloadly**, **AltStore**, **SideStore**, hoặc **Xcode**):
   - Kết nối iPhone 16 Pro Max (iOS 27.0) với Mac.
   - Kéo tệp `ILTimesheet-unsigned.ipa` vào công cụ ký, đăng nhập Apple Account để ký và cài đặt lên iPhone.
   - Trên iPhone: vào **Cài đặt → Cài đặt chung → Quản lý VPN & Thiết bị** và chọn **Tin cậy** chứng chỉ nhà phát triển của bạn (nếu được hỏi).

## 2. Kết nối Google Sheets riêng tư (chỉ làm 1 lần)
1. Mở ứng dụng **IL Timesheet** trên iPhone.
2. Nhấn biểu tượng **Cài đặt** (bánh răng ở góc trên bên phải).
3. Kiểm tra hai thông số (đã được điền sẵn nếu bản dựng dùng `Config/Local.xcconfig`, hoặc dán trực tiếp tại đây):
   - **Google OAuth iOS Client ID**
   - **Google Spreadsheet ID** (hoặc dán nguyên đường dẫn Google Sheets)
4. Nhấn **Đăng nhập bằng Google** và đăng nhập tài khoản Google của bạn (tài khoản sở hữu bảng tính riêng tư).
5. Nhấn **Đồng bộ ngay**. Ứng dụng sẽ đồng bộ hai chiều với Google Sheets; nếu bạn cài lại ứng dụng trên iPhone mới, chỉ cần nhập lại Spreadsheet ID và đăng nhập Google để khôi phục toàn bộ dữ liệu.

## 3. Thao tác hằng ngày (4 tab chính)
- **Chấm công**:
  - Nhấn **Chấm công** để chọn nhiều nhân công (tìm không dấu theo tên hoặc năm sinh), gán mã máy/công trình, hoặc tạo nhân công/mã máy mới ngay trong màn hình chấm công.
  - Chọn **Bắt đầu ngay** (theo giờ thực tế) hoặc **Nhập giờ** dạng chuỗi như `6h-9h30, 10h-11h, 11h30-12h15`.
  - Khi kết thúc ca, chọn **Tạm nghỉ (giữ nguyên mã máy)** hoặc **Kết thúc & thu hồi mã máy**.
  - Dùng **Vào loạt** / **Ra loạt** để thao tác nhanh cho hàng chục đến hàng trăm nhân công.
  - Phiên làm việc qua nửa đêm (`Asia/Ho_Chi_Minh`) được tự động tách gọn tại `24h00` sang ngày hôm sau.
- **Nhân công**:
  - Quản lý danh bạ nhân công (`Họ và tên · Năm sinh`), xem lịch sử chấm công / mã máy / trả lương của từng người.
  - Chuyển sang mục **Mã máy** để xem máy nào đang được ai giữ và thu hồi nhanh, hoặc mục **Công trình**.
- **Trả lương**:
  - Xem bảng lương theo tuần (Thứ 2 – Chủ nhật), ghi nhận thanh toán toàn phần, trả một phần hoặc **Trả lương hàng loạt** (tự động cảnh báo ngày thiếu giờ).
  - Bản ghi thanh toán cũ không bao giờ bị âm thầm thay đổi khi bạn sửa chấm công về sau — hệ thống sẽ hiện rõ chênh lệch cần điều chỉnh.
- **Báo cáo**:
  - Xem báo cáo theo **Tuần / Tháng / Quý / Năm / Tùy chọn**, lọc theo nhân công và công trình (giữ nguyên mốc 8h/ngày khi làm nhiều công trình trong cùng ngày).
  - Xuất trực tiếp tệp **Excel (.xlsx)** hoặc **CSV (.csv)** qua nút chia sẻ iOS, mở Google Sheets chính, hoặc tạo **bản báo cáo Google Sheets chỉ đọc** để chia sẻ mà không lộ dữ liệu nội bộ hay cấp quyền sửa.

## 4. Sao lưu cục bộ, khôi phục & nhập Excel
- Trong **Cài đặt & Đồng bộ**:
  - **Sao lưu toàn bộ dữ liệu (.json)**: Lưu trữ cả các thay đổi ngoại tuyến chưa kịp đồng bộ lên Google Sheets kèm mã kiểm tra toàn vẹn SHA-256.
  - **Khôi phục từ tệp sao lưu (.json)**: Khôi phục an toàn từ tệp `.json` đã lưu trong Tệp (Files).
  - **Nhập bảng chấm công tuần từ Excel (.xlsx)**: Nhập riêng tư bảng chấm công Excel hiện có vào ứng dụng; các dòng thiếu giờ (như `17h`, `18h50`) được giữ nguyên kèm cảnh báo để bạn bổ sung sau.

## 5. Xử lý xung đột khi sửa đồng thời trên iPhone và Google Sheets
- Bạn có thể chỉnh sửa trực tiếp các ô Thứ 2 – Chủ nhật (cột `E:K`) trên tab **`Chấm công tuần`** trong Google Sheets.
- Các cột tính giờ, lương và các tab hệ thống ẩn (`_Workers`, `_Sessions`, `_Payments`...) đã được bảo vệ để tránh sửa nhầm.
- Nếu cả iPhone (khi ngoại tuyến) và Google Sheets cùng sửa một ngày công, ứng dụng **không bao giờ tự ý ghi đè** — xung đột sẽ hiện trong **Cài đặt & Đồng bộ → Xung đột đồng bộ** để bạn chọn **Giữ trên máy** hoặc **Lấy từ Sheets**.

---

## 6. Physical Device Acceptance Checklist (iPhone 16 Pro Max — iOS 27.0)
*(Must be verified by the owner on the physical iPhone after signing and sideloading)*

- [ ] App installs cleanly via sideloading tool and displays name **IL Timesheet** with deep-navy clock + checkmark icon (no text).
- [ ] Light Mode and Dark Mode render cleanly across all 4 tabs (`Chấm công`, `Nhân công`, `Trả lương`, `Báo cáo`).
- [ ] Google Sign-In (`ASWebAuthenticationSession` OAuth 2.0 PKCE) succeeds and persists across app restarts (Keychain).
- [ ] Offline test: enable Airplane Mode, record attendance, kill & reopen app (data persists), disable Airplane Mode, verify sync to private Google Sheet.
- [ ] Bidirectional edit test: edit a Monday–Sunday cell in Google Sheets `Chấm công tuần`, tap **Đồng bộ ngay** in the app, confirm updated hours & daily wage appear.
- [ ] Export & Share test: export `.xlsx` and `.csv` from **Báo cáo** via the iOS Share Sheet and verify Vietnamese diacritics display properly.
- [ ] Backup & Restore test: export `.json` backup to Files and confirm restore integrity.
