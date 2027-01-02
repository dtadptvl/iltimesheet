import React, { useEffect, useState } from 'react';
import { X } from 'lucide-react';

// Ref-counted body scroll lock safe across stacked modals (e.g., Vào ca + Chọn máy)
// without mutating window.scrollY via position:fixed hacks.
let openModalLockCount = 0;
let savedBodyOverflow = '';

function lockBodyScroll(): () => void {
  if (typeof document === 'undefined') return () => {};
  if (openModalLockCount === 0) {
    savedBodyOverflow = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
  }
  openModalLockCount += 1;
  let released = false;
  return () => {
    if (released) return;
    released = true;
    openModalLockCount = Math.max(0, openModalLockCount - 1);
    if (openModalLockCount === 0) {
      document.body.style.overflow = savedBodyOverflow;
    }
  };
}

interface ModalProps {
  open: boolean;
  title: string;
  subtitle?: string;
  onClose: () => void;
  headerLeft?: React.ReactNode;
  headerRight?: React.ReactNode;
  hideCloseIcon?: boolean;
  stickySubheader?: React.ReactNode;
  footer?: React.ReactNode;
  maxWidthClass?: string;
  children: React.ReactNode;
}

export const Modal: React.FC<ModalProps> = ({
  open,
  title,
  subtitle,
  onClose,
  headerLeft,
  headerRight,
  hideCloseIcon = false,
  stickySubheader,
  footer,
  maxWidthClass = 'max-w-lg',
  children
}) => {
  const [mobileViewportMaxHeight, setMobileViewportMaxHeight] = useState<number | null>(null);

  useEffect(() => {
    if (!open) return;
    const unlock = lockBodyScroll();
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKey);
    return () => {
      window.removeEventListener('keydown', onKey);
      unlock();
    };
  }, [open, onClose]);

  // Adapt modal max-height smoothly to visualViewport on mobile when the virtual keyboard opens/closes
  // so focused inputs and footer actions remain reachable without viewport jumps.
  useEffect(() => {
    if (!open || typeof window === 'undefined' || !window.visualViewport) {
      setMobileViewportMaxHeight(null);
      return;
    }
    const vv = window.visualViewport;
    const syncViewport = () => {
      if (window.innerWidth >= 640) {
        setMobileViewportMaxHeight(null);
        return;
      }
      const nextHeight = Math.max(240, Math.floor(vv.height - 12));
      setMobileViewportMaxHeight((prev) => (prev === nextHeight ? prev : nextHeight));
    };
    syncViewport();
    vv.addEventListener('resize', syncViewport);
    window.addEventListener('resize', syncViewport);
    return () => {
      vv.removeEventListener('resize', syncViewport);
      window.removeEventListener('resize', syncViewport);
      setMobileViewportMaxHeight(null);
    };
  }, [open]);

  if (!open) return null;

  return (
    <div
      className="fixed inset-0 z-50 flex items-end sm:items-center justify-center bg-[var(--color-scrim)] p-0 sm:p-4 overscroll-contain"
      role="dialog"
      aria-modal="true"
      aria-label={title}
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) onClose();
      }}
    >
      <div
        style={mobileViewportMaxHeight ? { maxHeight: `${mobileViewportMaxHeight}px` } : undefined}
        className={`w-full ${maxWidthClass} max-h-[92dvh] flex flex-col bg-[var(--color-surface-elevated)] rounded-t-[10px] sm:rounded-[10px] border border-[var(--color-border-strong)] overflow-hidden`}
      >
        {headerLeft ? (
          <div className="grid grid-cols-[1fr_auto_1fr] items-center gap-2 px-3 sm:px-4 py-3 border-b border-[var(--color-border)] shrink-0">
            <div className="justify-self-start flex items-center">{headerLeft}</div>
            <div className="min-w-0 text-center">
              <h2 className="text-[1.0625rem] font-semibold tracking-[-0.01em] text-[var(--color-ink-primary)] truncate">
                {title}
              </h2>
              {subtitle && (
                <p className="text-[0.75rem] text-[var(--color-ink-secondary)] truncate mt-0.5 tabular-nums">{subtitle}</p>
              )}
            </div>
            <div className="justify-self-end flex items-center gap-1.5">
              {headerRight}
              {!hideCloseIcon && (
                <button
                  type="button"
                  onClick={onClose}
                  aria-label="Đóng"
                  className="min-h-10 min-w-10 inline-flex items-center justify-center rounded-[10px] text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)] hover:bg-[var(--color-surface-muted)] il-transition cursor-pointer"
                >
                  <X className="w-5 h-5" />
                </button>
              )}
            </div>
          </div>
        ) : (
          <div className="flex items-center justify-between gap-3 px-4 py-3.5 border-b border-[var(--color-border)] shrink-0">
            <div className="min-w-0">
              <h2 className="text-[1.0625rem] font-semibold tracking-[-0.01em] text-[var(--color-ink-primary)] truncate">
                {title}
              </h2>
              {subtitle && (
                <p className="text-[0.8125rem] text-[var(--color-ink-secondary)] truncate mt-0.5">{subtitle}</p>
              )}
            </div>
            <div className="flex items-center gap-1.5 shrink-0">
              {headerRight}
              {!hideCloseIcon && (
                <button
                  type="button"
                  onClick={onClose}
                  aria-label="Đóng"
                  className="min-h-10 min-w-10 inline-flex items-center justify-center rounded-[10px] text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)] hover:bg-[var(--color-surface-muted)] il-transition cursor-pointer"
                >
                  <X className="w-5 h-5" />
                </button>
              )}
            </div>
          </div>
        )}

        {stickySubheader && <div className="shrink-0">{stickySubheader}</div>}

        <div className="flex-1 min-h-0 overflow-y-auto overscroll-contain px-4 py-3.5 space-y-3.5">{children}</div>

        {footer && (
          <div className="px-3 sm:px-4 py-2.5 sm:py-3 border-t border-[var(--color-border)] bg-[var(--color-surface-subtle)] shrink-0 pb-safe">
            {footer}
          </div>
        )}
      </div>
    </div>
  );
};
