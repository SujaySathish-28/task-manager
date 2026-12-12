import { BrowserRouter, Route, Routes } from 'react-router-dom'
import AppLayout from './components/AppLayout'
import ProtectedRoute from './components/ProtectedRoute'
import { AuthProvider } from './context/AuthContext.jsx'
import Dashboard from './pages/Dashboard'
import Login from './pages/Login'
import NotFound from './pages/NotFound'
import Signup from './pages/Signup'
import Tasks from './pages/Tasks'
import TodoListDetails from './pages/TodoListDetails'
import TodoLists from './pages/TodoLists'
import VoiceAssistant from './pages/VoiceAssistant'
import Settings from './pages/Settings'

function App() {
  return <AuthProvider><BrowserRouter><Routes><Route path="/login" element={<Login />} /><Route path="/signup" element={<Signup />} /><Route element={<ProtectedRoute />}><Route element={<AppLayout />}><Route path="/" element={<Dashboard />} /><Route path="/tasks" element={<Tasks />} /><Route path="/todo-lists" element={<TodoLists />} /><Route path="/todo-lists/:id" element={<TodoListDetails />} /><Route path="/voice-assistant" element={<VoiceAssistant />} /><Route path="/settings" element={<Settings />} /><Route path="*" element={<NotFound />} /></Route></Route></Routes></BrowserRouter></AuthProvider>
}
export default App

