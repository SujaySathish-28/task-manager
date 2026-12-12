export function SettingsSection({ title, description, tone = 'default', children }) {
  const isDanger = tone === 'danger'
  return (
    <section className={`rounded-2xl border p-6 shadow-sm ${isDanger ? 'border-[#f0d4d4] bg-[#fffafa]' : 'border-[#dce6de] bg-white'}`}>
      <h2 className={`text-lg font-bold ${isDanger ? 'text-[#a34242]' : ''}`}>{title}</h2>
      {description && <p className="mt-1 text-sm text-[#718279]">{description}</p>}
      <div className="mt-6">{children}</div>
    </section>
  )
}

export function FieldMessage({ children, tone = 'error' }) {
  if (!children) return null
  const styles = tone === 'success' ? 'bg-[#e4f1e9] text-[#175c45]' : 'bg-[#fff0f0] text-[#a34242]'
  return <p role="status" className={`rounded-xl p-3 text-sm font-semibold ${styles}`}>{children}</p>
}

export const inputClass = 'w-full rounded-xl border border-[#cddbd0] px-4 py-3 font-normal outline-none focus:border-[#175c45]'

export const primaryButtonClass = 'rounded-xl bg-[#175c45] px-4 py-3 font-bold text-white transition hover:bg-[#124936] disabled:cursor-not-allowed disabled:opacity-60'

export const dangerButtonClass = 'rounded-xl bg-[#a34242] px-4 py-3 font-bold text-white transition hover:bg-[#8a3636] disabled:cursor-not-allowed disabled:opacity-60'

export const secondaryButtonClass = 'rounded-xl border border-[#cddbd0] bg-white px-4 py-3 font-bold text-[#16251f] transition hover:bg-[#f4f7f4] disabled:cursor-not-allowed disabled:opacity-60'