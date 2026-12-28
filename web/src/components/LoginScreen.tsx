import React, { useState } from 'react';
import { Lock, AlertCircle, Loader2 } from 'lucide-react';
import { ApiError, loginWithPasscode } from '../core/api';

interface LoginScreenProps {
  notice?: string | null;
  onSuccess: (auth: { csrfToken: string; operatorScopeId?: string; recoveryKey?: string }) => void;
}

export const LoginScreen: React.FC<LoginScreenProps> = ({ notice = null, onSuccess }) => {
  const [passcode, setPasscode] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!passcode.trim() || loading) return;
    setError(null);
    setLoading(true);
    try {
      const res = await loginWithPasscode(passcode.trim());
      setPasscode('');
      onSuccess({
        csrfToken: res.csrfToken,
        operatorScopeId: res.operatorScopeId,
        recoveryKey: res.recoveryKey
      });
    } catch (err) {
      if (err instanceof ApiError) {
        setError(err.message);
      } else {
        setError('Không thể kết nối máy chủ. Vui lòng thử lại.');
      }
    } finally {
      setLoading(false);
    }
  };

  return (
    <div className="min-h-[100dvh] flex items-center justify-center px-4 py-10 il-canvas">
      <div className="w-full max-w-[388px] il-hero-card p-7 space-y-6">
        <div className="flex items-center gap-3.5">
          <div className="w-12 h-12 rounded-[10px] bg-[var(--color-contrast-fill)] flex items-center justify-center shrink-0">
            <svg viewBox="0 0 64 64" className="w-8 h-8" aria-hidden="true">
              <circle cx="30" cy="32" r="18" fill="none" stroke="var(--color-contrast-ink)" strokeWidth="4.5" />
              <path d="M30 21v11l7 4" fill="none" stroke="var(--color-contrast-ink)" strokeWidth="4.5" strokeLinecap="round" strokeLinejoin="round" />
              <circle cx="47" cy="46" r="10" fill="var(--color-accent)" />
              <path d="M42.5 46l3 3 6-6.5" fill="none" stroke="var(--color-accent-ink)" strokeWidth="3" strokeLinecap="round" strokeLinejoin="round" />
            </svg>
          </div>
          <div className="min-w-0">
            <h1 className="text-[1.375rem] font-medium tracking-[-0.025em] text-[var(--color-ink-primary)]">
              IL Timesheet
            </h1>
            <p className="text-[0.8125rem] text-[var(--color-ink-secondary)] mt-0.5">
              Chấm công, giao máy và trả lương
            </p>
          </div>
        </div>

        <form onSubmit={handleSubmit} className="space-y-4">
          <div className="space-y-1.5">
            <label
              htmlFor="web-passcode"
              className="text-[0.8125rem] font-medium text-[var(--color-ink-secondary)] flex items-center gap-1.5"
            >
              <Lock className="w-3.5 h-3.5 text-[var(--color-ink-muted)]" />
              <span>Mã truy cập</span>
            </label>
            <input
              id="web-passcode"
              type="password"
              inputMode="numeric"
              autoComplete="current-password"
              autoFocus
              value={passcode}
              onChange={(e) => {
                setPasscode(e.target.value);
                if (error) setError(null);
              }}
              placeholder="Nhập mã truy cập"
              className="w-full min-h-12 px-4 py-2.5 il-input text-[1rem] tracking-[0.18em] text-center font-semibold il-transition"
            />
          </div>

          {notice && (
            <div
              data-testid="login-session-notice"
              className="flex items-start gap-2 p-3 rounded-[6px] il-badge-warn text-[0.8125rem]"
            >
              <AlertCircle className="w-4 h-4 shrink-0 mt-0.5" />
              <span>{notice}</span>
            </div>
          )}

          {error && (
            <div className="flex items-start gap-2 p-3 rounded-[6px] il-badge-bad text-[0.8125rem]">
              <AlertCircle className="w-4 h-4 shrink-0 mt-0.5" />
              <span>{error}</span>
            </div>
          )}

          <button
            type="submit"
            disabled={!passcode.trim() || loading}
            className="w-full min-h-11 il-btn-primary font-semibold text-[0.9375rem] flex items-center justify-center gap-2 il-transition cursor-pointer"
          >
            {loading && <Loader2 className="w-4 h-4 animate-spin" />}
            <span>{loading ? 'Đang xác thực…' : 'Đăng nhập'}</span>
          </button>
        </form>
      </div>
    </div>
  );
};
