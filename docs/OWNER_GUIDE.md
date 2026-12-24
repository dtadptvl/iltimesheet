# Hướng dẫn sử dụng & khôi phục — IL Timesheet V1

## 1. Tổng quan kiến trúc (Bản tự lưu trữ)
- **Ứng dụng iPhone**: Native SwiftUI tiếng Việt, hỗ trợ chế độ Sáng/Tối (Light/Dark Mode), hoạt động **hoàn toàn ngoại tuyến (offline-first)**.
- **Máy chủ đồng bộ**: Chạy độc lập trong Docker trên MiniPC (`SQLite WAL`), kết nối bảo mật qua **Cloudflare Tunnel HTTPS** tại **`https://il.esma.eu.org`** — hoạt động trực tiếp trên **Wi-Fi, 4G, 5G** mà không cần VPN hay Tailscale trên iPhone.
- **Bảo mật**: Xác thực bằng mã ghép nối dùng 1 lần để cấp khóa thiết bị riêng lưu trong **iOS Keychain**; có thể thu hồi từ xa bất kỳ lúc nào.
- **Sao lưu tự động**: Hàng giờ trên MiniPC + mã hóa **AES-256** trước khi tải lên kho riêng tư **Cloudflare R2 (`il-timesheet-backups`)**.

## 2. Ghép nối iPhone lần đầu (1 lần duy nhất)
1. Cài đặt tệp `ILTimesheet-unsigned.ipa` (đã ký/sideload) lên iPhone 16 Pro Max.
2. Mở **IL Timesheet** → nhấn biểu tượng bánh răng (**Cài đặt & Đồng bộ**) ở góc trên bên phải.
3. Địa chỉ máy chủ đã được điền sẵn: **`https://il.esma.eu.org`**.
4. Nhập **Mã ghép nối 1 lần** (dạng `XXXX-XXXX`) được tạo từ MiniPC:
   ```bash
   ssh minipc 'docker exec minipc-il-timesheet node src/cli.mjs pair-code create --ttl-minutes 30 --label "iPhone 16 Pro Max"'
   ```
5. Nhấn **Ghép nối thiết bị**. Khóa truy cập được lưu an toàn vào iOS Keychain — không cần đăng nhập lại hàng ngày.

## 3. Quy trình chấm công & giao/trả mã máy theo từng phiên
- **Bắt đầu phiên làm việc**: Chọn nhân công (tìm không dấu theo tên hoặc năm sinh, hoặc tạo mới ngay) → **bắt buộc chọn 1 mã máy đang sẵn sàng** (hoặc gõ mã máy mới để tự lưu vào danh bạ).
- **Kết thúc phiên làm việc**: Nhấn **Trả máy & ra** → giờ ra được ghi nhận ngay và **mã máy lập tức trở về trạng thái sẵn sàng** cho nhân công khác sử dụng.
- **Nhân công quay lại làm phiên tiếp theo**: Nhấn **Vào phiên mới** → chọn lại 1 mã máy sẵn sàng (có thể chọn máy hoàn toàn khác phiên trước; máy dùng gần nhất chỉ được gợi ý khi đang rảnh).
- **Vào/Ra hàng loạt**:
  - *Vào hàng loạt*: chọn nhiều nhân công và gán mã máy riêng cho từng người (ứng dụng tự chặn trùng mã máy).
  - *Ra hàng loạt*: kết thúc đồng loạt các phiên đang chạy và tự động thu hồi toàn bộ mã máy tương ứng.
- **Nhập giờ thủ công**: Hỗ trợ nhập nhanh theo chuỗi như `6h-9h30, 10h-11h, 11h30-12h15` hoặc chỉnh sửa có cấu trúc từng phiên + từng mã máy.

## 4. Quy tắc tính lương tuần (Thứ 2 – Chủ nhật, múi giờ Việt Nam)
- Tính độc lập theo từng nhân công, từng ngày lịch (cộng gộp tất cả các phiên trong ngày dù đổi máy hay đổi công trình, không tính thời gian nghỉ):
  - **Dưới 8 giờ/ngày**: `25.000 đ/giờ`
  - **Từ 8 giờ/ngày trở lên**: `30.000 đ/giờ` cho toàn bộ giờ làm ngày đó
  - **Luôn làm tròn lên** tới bội số `5.000 đ` gần nhất
- **Lương tuần** = tổng các ngày đã làm tròn lên.
- **Lịch sử trả lương bất biến**: Hỗ trợ trả đủ, trả một phần, trả hàng loạt, chặn trả trùng. Nếu sửa chấm công sau khi đã trả lương, ứng dụng giữ nguyên lịch sử cũ và hiển thị rõ khoản chênh lệch cần điều chỉnh.

## 5. Báo cáo, Xuất Excel/CSV & Nhập bảng Excel cũ
- Tab **Báo cáo** hỗ trợ lọc theo **Tuần / Tháng / Quý / Năm / Tùy chọn**, theo **Nhân công** và **Công trình**.
- Xuất tệp **Excel (`.xlsx`)** và **CSV (`.csv`)** qua iOS Share Sheet để gửi Zalo/Telegram/Mail hoặc mở trực tiếp trên Google Sheets.
- Nếu muốn nhập lại bảng chấm công tuần cũ từ Excel (`.xlsx`), mở **Cài đặt & Đồng bộ → Nhập bảng chấm công tuần từ Excel (.xlsx)**. Các dòng thiếu mốc giờ hoặc thiếu mã máy sẽ được giữ nguyên kèm cảnh báo để bổ sung sau.

## 6. Sao lưu & Khôi phục thảm họa
- **Trên iPhone**: Vào **Cài đặt & Đồng bộ → Sao lưu toàn bộ dữ liệu (.json)** (có mã kiểm tra toàn vẹn SHA-256, bảo toàn cả thay đổi chưa kịp đồng bộ).
- **Khi cài lại ứng dụng / đổi máy iPhone**: Chỉ cần ghép nối lại với `https://il.esma.eu.org` — ứng dụng tự động tải toàn bộ dữ liệu chuẩn từ máy chủ về máy.
- **Khi mất máy iPhone**: Thu hồi khóa thiết bị ngay trên MiniPC:
  ```bash
  ssh minipc 'docker exec minipc-il-timesheet node src/cli.mjs tokens list'
  ssh minipc 'docker exec minipc-il-timesheet node src/cli.mjs tokens revoke <deviceId>'
  ```
- **Khôi phục thảm họa độc lập (khi mất hoàn toàn MiniPC)**:
  - Khóa giải mã sao lưu (`com.dtadptvl.iltimesheet.dr.passphrase`) và khóa R2 giới hạn riêng cho bucket `il-timesheet-backups` (`com.dtadptvl.iltimesheet.dr.r2`) đã được lưu độc lập trong **macOS Login Keychain** trên MacBook Pro (không phụ thuộc đĩa MiniPC).
  - Chủ sở hữu có thể sao lưu bổ sung mật khẩu giải mã này vào trình quản lý mật khẩu / bản in an toàn nếu muốn.
  - Quy trình khôi phục trực tiếp từ MacBook (không cần kết nối MiniPC) được ghi chi tiết trong `dtadptvl/minipc/il-timesheet/README.md`.

---

## 7. Physical-Device Acceptance Checklist (iPhone 16 Pro Max, iOS 27.0)
The following on-device checks require the owner's physical iPhone after signing and sideloading `ILTimesheet-unsigned.ipa`:
1. Install signed IPA on iPhone 16 Pro Max (iOS 27.0) and verify the deep-navy clock+checkmark icon and app launch in both Light Mode and Dark Mode.
2. Over cellular 4G/5G (with no VPN/Tailscale enabled), open **Cài đặt & Đồng bộ**, enter a pairing code from MiniPC, and verify successful pairing and initial sync against `https://il.esma.eu.org`.
3. Test offline Airplane Mode attendance (start session with equipment, end session & return equipment, kill & reopen app), then re-enable network and confirm automatic sync completes cleanly.
4. Test native iOS Share Sheet export of `.xlsx` and `.csv` reports, plus optional runtime `.xlsx` import if desired.
