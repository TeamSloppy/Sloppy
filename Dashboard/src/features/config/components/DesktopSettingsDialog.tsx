import React, { useEffect, useRef } from "react";

export function DesktopSettingsDialog({ children, onClose }: {
  children: React.ReactNode;
  onClose: () => void;
}) {
  const dialog = useRef<HTMLDialogElement>(null);

  useEffect(() => {
    const element = dialog.current;
    element?.showModal();
    return () => element?.close();
  }, []);

  return <dialog ref={dialog} className="desktop-settings-dialog" aria-labelledby="desktop-settings-title"
    onCancel={(event) => { event.preventDefault(); onClose(); }}>
    <header className="desktop-settings-titlebar">
      <h1 id="desktop-settings-title">Settings</h1>
      <button type="button" aria-label="Close settings" onClick={onClose}>
        <span className="material-symbols-rounded" aria-hidden="true">close</span>
      </button>
    </header>
    {children}
  </dialog>;
}
