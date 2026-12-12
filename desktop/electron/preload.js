const { contextBridge, ipcRenderer } = require('electron')

let version = ''
try {
  version = ipcRenderer.sendSync('app:version')
} catch {
  version = ''
}

contextBridge.exposeInMainWorld('taskflowDesktop', Object.freeze({
  isDesktop: true,
  version,
}))
