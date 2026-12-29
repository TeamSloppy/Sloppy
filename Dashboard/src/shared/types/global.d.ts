declare global {
  interface SloppyClientConfig {
    apiBase?: string;
    desktopConnectionManaged?: boolean;
    desktopPlatform?: string;
    desktopInstance?: string;
    desktopInstanceId?: string;
    desktopRelay?: boolean;
    accentColor?: string;
    theme?: "minimal" | "brutalist" | "modern";
    features?: {
      sidebarProjectChats?: boolean;
    };
  }

  interface Window {
    sloppyDesktop?: {
      chooseServer: () => void;
      openConsole: () => void;
      openBrowser: () => void;
      workspaceBrowserAction: (id: string, action: "open" | "back" | "forward" | "reload" | "close", value?: string) => Promise<{ error?: string }>;
      workspaceBrowserLayout: (id: string | null, bounds: { x: number; y: number; width: number; height: number } | null) => void;
      onWorkspaceBrowserEvent: (callback: (event: {
        id: string;
      } & ({ type: "open"; url: string } | { type: "close" } | {
        type: "state"; url: string; title: string; loading: boolean; back: boolean; forward: boolean; error: string;
      })) => void) => () => void;
      onBrowserDraft: (callback: (text: string) => void) => () => void;
      openBackend: () => void;
      manageDevices: () => void;
      version: (check?: boolean) => Promise<{ current: string; latest?: string | null; available?: boolean }>;
      openReleases: () => void;
      preferences: (patch?: { engine?: string; zoom?: number; openLinks?: string; quitOnClose?: boolean }) => Promise<{
        engine: string; zoom: number; openLinks: string; quitOnClose: boolean; macOS: boolean;
        backend: { available: boolean; installed?: boolean; running?: boolean; location?: string };
      }>;
      directory: () => Promise<{ account: { name: string; email: string };
        devices: { id: string; name: string; status: string; online: boolean }[];
        instances: { id: string; name: string; host: string; space: string; status: string }[] } | null>;
      selectInstance: (id: string) => void;
      devices: (platform: string, id?: string) => Promise<{
        devices?: { name: string; id: string; state: string; ready: boolean }[]; preview?: string; error?: string;
      }>;
      stream: (id: string, action: "open" | "data" | "close", data?: string) => Promise<void>;
      listen: (id: string, callback: (type: "close" | "data", data?: string) => void) => () => void;
    };
    __SLOPPY_CONFIG__?: SloppyClientConfig;
    Terminal?: new (options?: Record<string, unknown>) => {
      cols: number;
      rows: number;
      open: (element: HTMLElement) => void;
      focus: () => void;
      write: (data: string) => void;
      writeln: (data: string) => void;
      clear: () => void;
      dispose: () => void;
      loadAddon: (addon: { fit?: () => void }) => void;
      onData: (handler: (data: string) => void) => void;
      onResize: (handler: (size: { cols: number; rows: number }) => void) => void;
    };
    FitAddon?: new () => {
      fit: () => void;
    };
  }
}

export {};
