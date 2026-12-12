const fs = require('node:fs')
const path = require('node:path')

const { app, BrowserWindow, Menu, dialog, ipcMain, session, shell } = require('electron')

const { resolveConfig } = require('./config')
const { createDesktopServer } = require('./server')

app.setName('Taskflow')
app.setAppUserModelId('com.taskflow.desktop')

const isHttpUrl = (value) => {
  try {
    const url = new URL(value)
    return url.protocol === 'http:' || url.protocol === 'https:'
  } catch {
    return false
  }
}

const isAppOrigin = (value) => {
  try {
    return new URL(value).origin === appOrigin
  } catch {
    return false
  }
}

const gotLock = app.requestSingleInstanceLock()
if (!gotLock) {
  app.quit()
} else {
  let mainWindow = null
  let desktopServer = null
  let appUrl = ''
  let appOrigin = ''

  ipcMain.on('app:version', (event) => {
    event.returnValue = app.getVersion()
  })

  const configurePermissions = () => {
    const defaultSession = session.defaultSession
    defaultSession.setPermissionRequestHandler((webContents, permission, callback, details) => {
      if (!webContents || !isAppOrigin(webContents.getURL())) {
        callback(false)
        return
      }
      if (permission === 'media') {
        const mediaTypes = details?.mediaTypes || []
        callback(mediaTypes.length === 0 || mediaTypes.includes('audio'))
        return
      }
      callback(permission === 'notifications')
    })
    defaultSession.setPermissionCheckHandler((webContents, permission, requestingOrigin) => {
      if (permission === 'media' || permission === 'notifications') return requestingOrigin === appOrigin
      return false
    })
  }

  const checkBackendHealth = async () => {
    try {
      const response = await fetch(`${appOrigin}/api/health`, { signal: AbortSignal.timeout(5000) })
      return response.ok
    } catch {
      return false
    }
  }

  const createWindow = async () => {
    mainWindow = new BrowserWindow({
      width: 1280,
      height: 840,
      minWidth: 1024,
      minHeight: 700,
      show: false,
      backgroundColor: '#f4f7f4',
      title: 'Taskflow',
      icon: path.join(__dirname, '..', 'build', 'icon.ico'),
      webPreferences: {
        preload: path.join(__dirname, 'preload.js'),
        contextIsolation: true,
        nodeIntegration: false,
        sandbox: true,
        webviewTag: false,
        spellcheck: false,
      },
    })

    mainWindow.once('ready-to-show', () => mainWindow.show())
    mainWindow.on('closed', () => {
      mainWindow = null
    })
    mainWindow.webContents.setWindowOpenHandler(({ url }) => {
      if (isHttpUrl(url)) shell.openExternal(url)
      return { action: 'deny' }
    })
    mainWindow.webContents.on('will-navigate', (event, url) => {
      if (isAppOrigin(url)) return
      event.preventDefault()
      if (isHttpUrl(url)) shell.openExternal(url)
    })

    await mainWindow.loadURL(appUrl)
  }

  const start = async () => {
    const config = resolveConfig(app.getAppPath())
    const devUrl = process.env.TASKFLOW_DEV_URL

    if (devUrl) {
      appUrl = devUrl
    } else {
      const rendererDir = path.join(app.getAppPath(), 'renderer')
      if (!fs.existsSync(path.join(rendererDir, 'index.html'))) {
        await dialog.showMessageBox({
          type: 'error',
          title: 'Taskflow',
          message: 'The desktop renderer is missing.',
          detail: 'Run "npm run build:renderer" before starting the desktop app.',
        })
        app.quit()
        return
      }
      desktopServer = await createDesktopServer({ rendererDir, ...config })
      appUrl = desktopServer.origin
    }

    appOrigin = new URL(appUrl).origin
    configurePermissions()

    if (app.isPackaged) {
      const healthy = await checkBackendHealth()
      if (!healthy) {
        const { response } = await dialog.showMessageBox({
          type: 'warning',
          title: 'Taskflow server unreachable',
          message: 'Taskflow could not reach its server.',
          detail: 'Check your internet connection and the server URL configured for this build.',
          buttons: ['Continue', 'Quit'],
          defaultId: 0,
          cancelId: 1,
        })
        if (response === 1) {
          app.quit()
          return
        }
      }
    }

    await createWindow()
  }

  app.on('second-instance', () => {
    if (!mainWindow) return
    if (mainWindow.isMinimized()) mainWindow.restore()
    mainWindow.focus()
  })

  app.whenReady().then(() => {
    if (app.isPackaged) Menu.setApplicationMenu(null)
    return start()
  }).catch(async (error) => {
    await dialog.showMessageBox({
      type: 'error',
      title: 'Taskflow failed to start',
      message: error?.message || 'Unknown startup error.',
    })
    app.quit()
  })

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0 && appUrl) createWindow()
  })

  app.on('window-all-closed', () => {
    if (process.platform !== 'darwin') app.quit()
  })

  app.on('before-quit', () => {
    desktopServer?.close()
  })
}
