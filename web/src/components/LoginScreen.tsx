import React, { useState } from 'react';
import { Lock, AlertCircle, Loader2 } from 'lucide-react';
import { ApiError, loginWithPasscode } from '../core/api';

interface LoginScreenProps {
  onSuccess: (csrfToken: string) => void;
}

export const LoginScreen: React.FC<LoginScreenProps> = ({ onSuccess }) => {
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
      onSuccess(res.csrfToken);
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
      <div className="w-full max-w-[380px] il-card p-7 space-y-6 shadow-sm">
        <div className="flex items-center gap-3.5">
          <div className="w-12 h-12 rounded-[12px] bg-[#131518] dark:bg-[#232833] flex items-center justify-center shrink-0">
            <svg viewBox="0 0 64 64" className="w-8 h-8" aria-hidden="true">
              <circle cx="30" cy="32" r="18" fill="none" stroke="#FFFFFF" strokeWidth="4.5" />
              <path d="M30 21v11l7 4" fill="none" stroke="#FFFFFF" strokeWidth="4.5" strokeLinecap="round" strokeLinejoin="round" />
              <circle cx="47" cy="46" r="10" fill="#1E4ED8" />
              <path d="M42.5 46l3 3 6-6.5" fill="none" stroke="#FFFFFF" strokeWidth="3" strokeLinecap="round" strokeLinejoin="round" />
            </svg>
          </div>
          <div className="min-w-0">
            <h1 className="text-[1.25rem] font-bold tracking-[-0.02em] text-[var(--color-ink-primary)]">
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
              className="text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)] flex items-center gap-1.5"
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
              className="w-full min-h-12 px-4 py-2.5 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface-subtle)] text-[1rem] tracking-[0.22em] text-center font-semibold text-[var(--color-ink-primary)] focus:outline-none focus:ring-2 focus:ring-[var(--color-primary)] focus:border-[var(--color-primary)] il-transition"
            />
          </div>

          {error && (
            <div className="flex items-start gap-2 p-3 rounded-[10px] bg-[var(--color-destructive-bg)] border border-[var(--color-destructive-border)] text-[0.8125rem] text-[var(--color-destructive)]">
              <AlertCircle className="w-4 h-4 shrink-0 mt-0.5" />
              <span>{error}</span>
            </div>
          )}

          <button
            type="submit"
            disabled={!passcode.trim() || loading}
            className="w-full min-h-11 rounded-[10px] il-btn-primary disabled:opacity-45 font-semibold text-[0.9375rem] flex items-center justify-center gap-2 il-transition cursor-pointer"
          >
            {loading && <Loader2 className="w-4 h-4 animate-spin" />}
            <span>{loading ? 'Đang xác thực...' : 'Đăng nhập'}</span>
          </button>
        </form>
      </div>
    </div>
  );
};
