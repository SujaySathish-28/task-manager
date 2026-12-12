import { render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import Tasks from '../pages/Tasks'

const taskService = vi.hoisted(() => ({
  listTasks: vi.fn(),
  createTask: vi.fn(),
  updateTask: vi.fn(),
  deleteTask: vi.fn(),
  getTask: vi.fn(),
}))

vi.mock('../services/taskService', () => taskService)

const ok = (data, message = 'ok') => ({ data: { success: true, data, error: null, message } })
const fail = (message, status = 422) => ({ response: { data: { success: false, data: null, error: { message } }, status } })

const task = (overrides = {}) => ({ _id: 't1', title: 'Study DBMS', description: 'Revise chapter 4', dueDateTime: null, priority: 'High', status: 'Pending', ...overrides })

const renderPage = () => render(<MemoryRouter><Tasks /></MemoryRouter>)

describe('Tasks', () => {
  beforeEach(() => {
    taskService.listTasks.mockResolvedValue(ok({ tasks: [task()] }))
    taskService.createTask.mockResolvedValue(ok({ task: task({ _id: 't2', title: 'New task' }) }, 'Task created.'))
    taskService.updateTask.mockResolvedValue(ok({ task: task({ status: 'Completed' }) }, 'Task updated.'))
    taskService.deleteTask.mockResolvedValue(ok({ task: task() }, 'Task deleted.'))
  })

  it('lists the tasks returned by the API', async () => {
    renderPage()
    expect(await screen.findByRole('heading', { name: 'Study DBMS' })).toBeInTheDocument()
    expect(screen.getByText('High priority')).toBeInTheDocument()
    expect(screen.getByText('Revise chapter 4')).toBeInTheDocument()
  })

  it('requests every task on first load', async () => {
    renderPage()
    await waitFor(() => expect(taskService.listTasks).toHaveBeenCalledTimes(1))
    expect(taskService.listTasks).toHaveBeenCalledWith({})
  })

  it('creates a task and prepends it to the list', async () => {
    renderPage()
    await screen.findByRole('heading', { name: 'Study DBMS' })
    await userEvent.click(screen.getByRole('button', { name: '+ Add task' }))
    await userEvent.type(screen.getByLabelText('Title'), 'New task')
    await userEvent.click(screen.getByRole('button', { name: 'Add task' }))

    await waitFor(() => expect(taskService.createTask).toHaveBeenCalled())
    expect(taskService.createTask.mock.calls[0][0]).toMatchObject({ title: 'New task', priority: 'Medium', status: 'Pending' })
    expect(taskService.createTask.mock.calls[0][0].dueDateTime).toBeNull()
    expect(await screen.findByText('Task created.')).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'New task' })).toBeInTheDocument()
  })

  it('rejects an empty title before calling the API', async () => {
    renderPage()
    await userEvent.click(await screen.findByRole('button', { name: '+ Add task' }))
    await userEvent.click(screen.getByRole('button', { name: 'Add task' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Add a title before saving.')
    expect(taskService.createTask).not.toHaveBeenCalled()
  })

  it('surfaces a server validation error', async () => {
    taskService.createTask.mockRejectedValue(fail('Title is required and must be 160 characters or fewer.'))
    renderPage()
    await userEvent.click(await screen.findByRole('button', { name: '+ Add task' }))
    await userEvent.type(screen.getByLabelText('Title'), 'New task')
    await userEvent.click(screen.getByRole('button', { name: 'Add task' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('Title is required and must be 160 characters or fewer.')
  })

  it('marks a task complete', async () => {
    renderPage()
    const card = (await screen.findByRole('heading', { name: 'Study DBMS' })).closest('article')
    await userEvent.click(within(card).getByRole('button', { name: 'Complete' }))

    await waitFor(() => expect(taskService.updateTask).toHaveBeenCalledWith('t1', { status: 'Completed' }))
    expect(await screen.findByText('Task marked complete.')).toBeInTheDocument()
  })

  it('prefills the edit form with the current task values', async () => {
    renderPage()
    const card = (await screen.findByRole('heading', { name: 'Study DBMS' })).closest('article')
    await userEvent.click(within(card).getByRole('button', { name: 'Edit' }))

    expect(await screen.findByRole('heading', { name: 'Edit task' })).toBeInTheDocument()
    expect(screen.getByLabelText('Title')).toHaveValue('Study DBMS')
    expect(screen.getByLabelText('Description')).toHaveValue('Revise chapter 4')
    expect(screen.getByLabelText('Priority')).toHaveValue('High')
  })

  it('saves an edited task and keeps the list in place', async () => {
    taskService.listTasks.mockResolvedValue(ok({ tasks: [task()] }))
    taskService.updateTask.mockResolvedValue(ok({ task: task({ title: 'Study DBMS final' }) }, 'Task updated.'))
    renderPage()
    const card = (await screen.findByRole('heading', { name: 'Study DBMS' })).closest('article')
    await userEvent.click(within(card).getByRole('button', { name: 'Edit' }))

    const title = await screen.findByLabelText('Title')
    await userEvent.clear(title)
    await userEvent.type(title, 'Study DBMS final')
    await userEvent.click(screen.getByRole('button', { name: 'Save changes' }))

    await waitFor(() => expect(taskService.updateTask).toHaveBeenCalled())
    expect(await screen.findByRole('heading', { name: 'Study DBMS final' })).toBeInTheDocument()
    expect(taskService.createTask).not.toHaveBeenCalled()
  })

  it('does not delete a task when the confirmation is dismissed', async () => {
    vi.spyOn(window, 'confirm').mockReturnValue(false)
    renderPage()
    const card = (await screen.findByRole('heading', { name: 'Study DBMS' })).closest('article')
    await userEvent.click(within(card).getByRole('button', { name: 'Delete' }))
    expect(taskService.deleteTask).not.toHaveBeenCalled()
  })

  it('deletes a task once the confirmation is accepted', async () => {
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    renderPage()
    const card = (await screen.findByRole('heading', { name: 'Study DBMS' })).closest('article')
    await userEvent.click(within(card).getByRole('button', { name: 'Delete' }))

    await waitFor(() => expect(taskService.deleteTask).toHaveBeenCalledWith('t1'))
    expect(await screen.findByText('Task deleted.')).toBeInTheDocument()
  })

  it('refetches when the voice assistant signals a refresh', async () => {
    renderPage()
    await screen.findByRole('heading', { name: 'Study DBMS' })
    expect(taskService.listTasks).toHaveBeenCalledTimes(1)

    window.dispatchEvent(new Event('tasks:refresh'))
    await waitFor(() => expect(taskService.listTasks).toHaveBeenCalledTimes(2))
  })

  it('sends only the filters that have a value', async () => {
    renderPage()
    await screen.findByRole('heading', { name: 'Study DBMS' })
    await userEvent.selectOptions(screen.getByLabelText('Filter by status'), 'Pending')

    await waitFor(() => expect(taskService.listTasks).toHaveBeenLastCalledWith({ status: 'Pending' }))
  })

  it('shows a retryable error when the list cannot be loaded', async () => {
    taskService.listTasks.mockRejectedValue(fail('Something went wrong.', 500))
    renderPage()
    expect(await screen.findByRole('alert')).toBeInTheDocument()
    expect(taskService.listTasks).toHaveBeenCalledTimes(1)
  })

  it('hides the complete action for an already completed task', async () => {
    taskService.listTasks.mockResolvedValue(ok({ tasks: [task({ status: 'Completed' })] }))
    renderPage()
    const card = (await screen.findByRole('heading', { name: 'Study DBMS' })).closest('article')
    expect(within(card).queryByRole('button', { name: 'Complete' })).not.toBeInTheDocument()
    expect(within(card).getByRole('button', { name: 'Edit' })).toBeInTheDocument()
  })

  it('renders an empty state when there are no tasks', async () => {
    taskService.listTasks.mockResolvedValue(ok({ tasks: [] }))
    renderPage()
    expect(await screen.findByRole('heading', { name: 'No tasks found' })).toBeInTheDocument()
    expect(screen.getByText('Create a task or adjust your filters to get started.')).toBeInTheDocument()
  })
})