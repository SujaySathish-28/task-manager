const DEFAULT_DOWNLOAD_URL = 'https://github.com/SujaySathish-28/task-manager/releases/latest/download/Taskflow-Setup.exe'

const getDesktopInfo = () => (typeof window !== 'undefined' ? window.taskflowDesktop : null)

function DownloadApp({ variant = 'card' }) {
  const desktop = getDesktopInfo()
  const downloadUrl = import.meta.env.VITE_DESKTOP_DOWNLOAD_URL || DEFAULT_DOWNLOAD_URL

  if (variant === 'compact') {
    if (desktop?.isDesktop) return null
    return (
      <p className="mt-6 text-center text-sm text-[#718279]">
        Prefer the desktop app?{' '}
        <a href={downloadUrl} target="_blank" rel="noreferrer" className="font-semibold text-[#175c45] hover:underline">
          Download for Windows
        </a>
      </p>
    )
  }

  if (desktop?.isDesktop) {
    return (
      <div className="rounded-xl bg-[#e4f1e9] p-4">
        <p className="text-sm font-semibold text-[#175c45]">
          You are using the Taskflow desktop app{desktop.version ? ` (v${desktop.version})` : ''}.
        </p>
        <p className="mt-1 text-xs text-[#4f6b5d]">Desktop and web share the same workspace, so every change stays in sync.</p>
      </div>
    )
  }

  return (
    <div className="rounded-xl border border-[#dce6de] bg-[#fbfdfb] p-5">
      <div className="flex flex-wrap items-center justify-between gap-4">
        <div>
          <p className="text-sm font-bold">Taskflow for Windows</p>
          <p className="mt-1 text-xs text-[#718279]">Install the desktop app for the same tasks, lists, assistant, and reminders.</p>
        </div>
        <a href={downloadUrl} target="_blank" rel="noreferrer" className="rounded-xl bg-[#175c45] px-4 py-2.5 text-sm font-bold text-white transition hover:bg-[#124936]">
          Download for Windows
        </a>
      </div>
      <p className="mt-3 text-xs text-[#809389]">Windows 10/11 · Installer (.exe)</p>
    </div>
  )
}

export default DownloadApp
