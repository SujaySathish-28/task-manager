const app = require('./app')
const connectDatabase = require('./config/database')
const { mongoUri, port } = require('./config/env')

const startServer = async () => {
  try {
    await connectDatabase(mongoUri)
    app.listen(port, () => console.log(`API listening on http://localhost:${port}`))
  } catch (error) {
    console.error('Unable to start server:', error.message)
    process.exit(1)
  }
}

startServer()