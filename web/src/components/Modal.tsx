import React, { useEffect, useState } from 'react';
import { X } from 'lucide-react';

// Ref-counted body scroll lock safe across stacked modals (e.g., Vào ca + Chọn máy)
// while preserving and restoring window.scrollY on close.
let openModalLockCount = 0;
let savedBodyOverflow = '';
let savedScrollY = 0;

function lockBodyScroll(): () => void {
  if (typeof document === 'undefined' || typeof window === 'undefined') return () => {};
  if (openModalLockCount === 0) {
    savedBodyOverflow = document.body.style.overflow;
    savedScrollY = window.scrollY;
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
      if (Math.abs(window.scrollY - savedScrollY) > 2) {
        window.scrollTo({ top: savedScrollY, behavior: 'auto' });
      }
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
  /**
   * Presents long operational workflows (Vào ca, Ra ca, Chi tiết chấm công, Chọn máy)
   * full-screen on narrow mobile viewports (<640px) anchored to `window.visualViewport`
   * so software keyboard appearance/dismissal or empty search results never shrink or
   * displace the screen. Desktop (>=640px) keeps standard centered modal presentation.
   */
  mobileFullScreen?: boolean;
  /** Uses a single compact header row without excess vertical padding. */
  compactHeader?: boolean;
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
  mobileFullScreen = false,
  compactHeader = false,
  children
}) => {
  const [mobileViewportBox, setMobileViewportBox] = useState<{ top: number; height: number; keyboardOpen: boolean } | null>(null);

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

  // For full-screen mobile operational workflows, track visualViewport `offsetTop` AND `height`
  // on both `resize` and `scroll` so the operational screen fills 100% of the visible viewport
  // above the software keyboard without exposing the background page or collapsing when content shrinks.
  useEffect(() => {
    if (!open || !mobileFullScreen || typeof window === 'undefined' || !window.visualViewport) {
      setMobileViewportBox(null);
      return;
    }
    const vv = window.visualViewport;
    const syncViewport = () => {
      if (window.innerWidth >= 640) {
        setMobileViewportBox(null);
        return;
      }
      const nextTop = Math.max(0, Math.round(vv.offsetTop));
      const nextHeight = Math.max(240, Math.round(vv.height));
      const keyboardOpen = window.innerHeight - nextHeight > 100;
      setMobileViewportBox((prev) =>
        prev && prev.top === nextTop && prev.height === nextHeight && prev.keyboardOpen === keyboardOpen
          ? prev
          : { top: nextTop, height: nextHeight, keyboardOpen }
      );
    };
    syncViewport();
    vv.addEventListener('resize', syncViewport);
    vv.addEventListener('scroll', syncViewport);
    window.addEventListener('resize', syncViewport);
    return () => {
      vv.removeEventListener('resize', syncViewport);
      vv.removeEventListener('scroll', syncViewport);
      window.removeEventListener('resize', syncViewport);
      setMobileViewportBox(null);
    };
  }, [open, mobileFullScreen]);

  if (!open) return null;

  const overlayStyle: React.CSSProperties | undefined =
    mobileFullScreen && mobileViewportBox
      ? {
          top: `${mobileViewportBox.top}px`,
          height: `${mobileViewportBox.height}px`,
          left: 0,
          right: 0,
          bottom: 'auto'
        }
      : undefined;

  const headerPaddingClass = compactHeader
    ? mobileFullScreen
      ? 'px-3.5 py-2 pt-safe sm:px-4 sm:py-3 sm:pt-3'
      : 'px-4 py-2.5 sm:py-3'
    : mobileFullScreen
      ? 'px-4 py-3 pt-safe sm:py-3.5 sm:pt-3.5'
      : 'px-4 py-3.5';

  const isMobileKeyboardOpen = Boolean(mobileFullScreen && mobileViewportBox?.keyboardOpen);

  return (
    <>
      {mobileFullScreen && (
        <div
          aria-hidden="true"
          data-testid="mobile-fullscreen-canvas-shield"
          className="sm:hidden fixed inset-0 z-40 bg-[var(--color-canvas)]"
        />
      )}
      <div
        style={overlayStyle}
        data-modal-presentation={mobileFullScreen ? 'mobile-fullscreen' : 'dialog'}
        data-keyboard-open={isMobileKeyboardOpen ? 'true' : 'false'}
        className={
          mobileFullScreen
            ? 'fixed inset-0 z-50 flex items-stretch sm:items-center justify-center bg-[var(--color-surface-elevated)] sm:bg-[var(--color-scrim)] p-0 sm:p-4 overscroll-contain'
            : 'fixed inset-0 z-50 flex items-center justify-center bg-[var(--color-scrim)] p-3 sm:p-4 overscroll-contain'
        }
        role="dialog"
        aria-modal="true"
        aria-label={title}
        onMouseDown={(e) => {
          if (e.target === e.currentTarget) onClose();
        }}
      >
      <div
        className={
          mobileFullScreen
            ? `w-full h-full sm:h-auto ${maxWidthClass} sm:max-h-[92dvh] flex flex-col bg-[var(--color-surface-elevated)] rounded-none sm:rounded-[10px] border-0 sm:border sm:border-[var(--color-border-strong)] overflow-hidden`
            : `w-full ${maxWidthClass} max-h-[85dvh] sm:max-h-[92dvh] flex flex-col bg-[var(--color-surface-elevated)] rounded-[10px] border border-[var(--color-border-strong)] overflow-hidden`
        }
      >
        {headerLeft ? (
          <div className={`grid grid-cols-[1fr_auto_1fr] items-center gap-2 ${headerPaddingClass} border-b border-[var(--color-border)] shrink-0`}>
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
          <div className={`flex items-center justify-between gap-3 ${headerPaddingClass} border-b border-[var(--color-border)] shrink-0`}>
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

        <div className="flex-1 min-h-0 overflow-y-auto overscroll-contain px-3.5 sm:px-4 py-3 space-y-3">{children}</div>

        {footer && (
          <div
            className={`px-3 sm:px-4 py-2 sm:py-3 border-t border-[var(--color-border)] bg-[var(--color-surface-subtle)] shrink-0 ${
              isMobileKeyboardOpen ? 'pb-2' : 'pb-safe'
            }`}
          >
            {footer}
          </div>
        )}
      </div>
      </div>
    </>
  );
};
