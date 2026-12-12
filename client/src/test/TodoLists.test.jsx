import { render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter, Route, Routes } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import TodoLists from '../pages/TodoLists'
import TodoListDetails from '../pages/TodoListDetails'

const todoService = vi.hoisted(() => ({
  listTodoLists: vi.fn(),
  createTodoList: vi.fn(),
  updateTodoList: vi.fn(),
  deleteTodoList: vi.fn(),
  getTodoList: vi.fn(),
  createTodoItem: vi.fn(),
  updateTodoItem: vi.fn(),
  deleteTodoItem: vi.fn(),
}))

vi.mock('../services/todoService', () => todoService)

const ok = (data, message = 'ok') => ({ data: { success: true, data, error: null, message } })
const fail = (message, status = 422) => ({ response: { data: { success: false, data: null, error: { message } }, status } })

const list = (overrides = {}) => ({ _id: 'l1', name: 'Shopping', progress: { completed: 1, total: 4 }, ...overrides })
const detail = (overrides = {}) => ({
  list: { _id: 'l1', name: 'Shopping' },
  items: [
    { _id: 'i1', title: 'Milk', isCompleted: true },
    { _id: 'i2', title: 'Bread', isCompleted: false },
  ],
  progress: { completed: 1, total: 2 },
  ...overrides,
})

describe('TodoLists', () => {
  beforeEach(() => {
    todoService.listTodoLists.mockResolvedValue(ok({ lists: [list()] }))
  })

  const renderPage = () => render(<MemoryRouter><TodoLists /></MemoryRouter>)

  it('lists the owned lists with their progress', async () => {
    renderPage()
    expect(await screen.findByText('Shopping')).toBeInTheDocument()
    expect(screen.getByText('1 of 4 completed')).toBeInTheDocument()
    expect(screen.getByText('25%')).toBeInTheDocument()
  })

  it('shows an actionable empty state', async () => {
    todoService.listTodoLists.mockResolvedValue(ok({ lists: [] }))
    renderPage()
    expect(await screen.findByRole('heading', { name: 'No lists yet' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Create your first list' })).toBeInTheDocument()
  })

  it('creates a list and prepends it', async () => {
    todoService.createTodoList.mockResolvedValue(ok({ list: list({ _id: 'l2', name: 'College Work', progress: { completed: 0, total: 0 } }) }, 'To-Do list created.'))
    renderPage()
    await userEvent.click(await screen.findByRole('button', { name: '+ Add list' }))
    await userEvent.type(screen.getByLabelText('List name'), 'College Work')
    await userEvent.click(screen.getByRole('button', { name: 'Create list' }))

    await waitFor(() => expect(todoService.createTodoList).toHaveBeenCalledWith({ name: 'College Work' }))
    expect(await screen.findByText('To-Do list created.')).toBeInTheDocument()
    expect(screen.getByText('College Work')).toBeInTheDocument()
  })

  it('validates an empty list name before calling the API', async () => {
    renderPage()
    await userEvent.click(await screen.findByRole('button', { name: '+ Add list' }))
    await userEvent.click(screen.getByRole('button', { name: 'Create list' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('List name is required.')
    expect(todoService.createTodoList).not.toHaveBeenCalled()
  })

  it('surfaces a server error when creation fails', async () => {
    todoService.createTodoList.mockRejectedValue(fail('List name is required.'))
    renderPage()
    await userEvent.click(await screen.findByRole('button', { name: '+ Add list' }))
    await userEvent.type(screen.getByLabelText('List name'), 'Shopping')
    await userEvent.click(screen.getByRole('button', { name: 'Create list' }))

    expect(await screen.findByRole('alert')).toHaveTextContent('List name is required.')
  })

  it('does not delete a list when the confirmation is dismissed', async () => {
    vi.spyOn(window, 'confirm').mockReturnValue(false)
    renderPage()
    await userEvent.click(await screen.findByRole('button', { name: 'Delete' }))
    expect(todoService.deleteTodoList).not.toHaveBeenCalled()
  })

  it('deletes a list once the confirmation is accepted', async () => {
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    todoService.deleteTodoList.mockResolvedValue(ok({ list: list() }, 'To-Do list deleted.'))
    renderPage()
    await userEvent.click(await screen.findByRole('button', { name: 'Delete' }))

    await waitFor(() => expect(todoService.deleteTodoList).toHaveBeenCalledWith('l1'))
    expect(await screen.findByRole('heading', { name: 'No lists yet' })).toBeInTheDocument()
  })
})

describe('TodoListDetails', () => {
  beforeEach(() => {
    todoService.getTodoList.mockResolvedValue(ok(detail()))
  })

  const renderPage = () => render(
    <MemoryRouter initialEntries={['/todo-lists/l1']}>
      <Routes>
        <Route path="/todo-lists/:id" element={<TodoListDetails />} />
      </Routes>
    </MemoryRouter>,
  )

  it('renders the list, its items, and progress', async () => {
    renderPage()
    expect(await screen.findByRole('heading', { name: 'Shopping' })).toBeInTheDocument()
    expect(screen.getByText('1 of 2 items completed')).toBeInTheDocument()
    expect(screen.getByText('Milk')).toBeInTheDocument()
    expect(screen.getByText('Bread')).toBeInTheDocument()
    expect(screen.getByRole('checkbox', { name: 'Complete Milk' })).toBeChecked()
    expect(screen.getByRole('checkbox', { name: 'Complete Bread' })).not.toBeChecked()
  })

  it('adds an item and refreshes from the server', async () => {
    todoService.createTodoItem.mockResolvedValue(ok({ item: { _id: 'i3', title: 'Eggs' } }, 'To-Do item added.'))
    renderPage()
    await screen.findByRole('heading', { name: 'Shopping' })
    await userEvent.type(screen.getByLabelText('Item title'), 'Eggs')
    await userEvent.click(screen.getByRole('button', { name: 'Add item' }))

    await waitFor(() => expect(todoService.createTodoItem).toHaveBeenCalledWith('l1', { title: 'Eggs' }))
    expect(todoService.getTodoList).toHaveBeenCalledTimes(2)
  })

  it('toggles an item to completed', async () => {
    todoService.updateTodoItem.mockResolvedValue(ok({ item: { _id: 'i2', title: 'Bread', isCompleted: true } }, 'To-Do item updated.'))
    renderPage()
    await userEvent.click(await screen.findByRole('checkbox', { name: 'Complete Bread' }))

    await waitFor(() => expect(todoService.updateTodoItem).toHaveBeenCalledWith('l1', 'i2', { isCompleted: true }))
  })

  it('reopens a completed item', async () => {
    todoService.updateTodoItem.mockResolvedValue(ok({ item: { _id: 'i1', title: 'Milk', isCompleted: false } }, 'To-Do item updated.'))
    renderPage()
    await userEvent.click(await screen.findByRole('checkbox', { name: 'Complete Milk' }))

    await waitFor(() => expect(todoService.updateTodoItem).toHaveBeenCalledWith('l1', 'i1', { isCompleted: false }))
  })

  it('loads the list named by the route id', async () => {
    renderPage()
    await waitFor(() => expect(todoService.getTodoList).toHaveBeenCalledWith('l1'))
  })

  it('shows an empty state and 0% progress for an empty list', async () => {
    todoService.getTodoList.mockResolvedValue(ok({ list: { _id: 'l1', name: 'Empty' }, items: [], progress: { completed: 0, total: 0 } }))
    renderPage()
    expect(await screen.findByRole('heading', { name: 'This list is empty' })).toBeInTheDocument()
    expect(screen.getByText('0 of 0 items completed')).toBeInTheDocument()
    expect(screen.getByText('0% complete')).toBeInTheDocument()
  })

  it('reports a missing list instead of rendering a broken page', async () => {
    todoService.getTodoList.mockRejectedValue(fail('To-Do list not found.', 404))
    renderPage()
    expect(await screen.findByRole('alert')).toHaveTextContent('To-Do list not found.')
  })

  it('does not delete an item when the confirmation is dismissed', async () => {
    vi.spyOn(window, 'confirm').mockReturnValue(false)
    renderPage()
    const row = (await screen.findByText('Bread')).closest('li')
    await userEvent.click(within(row).getByRole('button', { name: 'Delete' }))
    expect(todoService.deleteTodoItem).not.toHaveBeenCalled()
  })

  it('deletes an item once the confirmation is accepted', async () => {
    vi.spyOn(window, 'confirm').mockReturnValue(true)
    todoService.deleteTodoItem.mockResolvedValue(ok({ item: { _id: 'i2', title: 'Bread' } }, 'To-Do item deleted.'))
    renderPage()
    const row = (await screen.findByText('Bread')).closest('li')
    await userEvent.click(within(row).getByRole('button', { name: 'Delete' }))

    await waitFor(() => expect(todoService.deleteTodoItem).toHaveBeenCalledWith('l1', 'i2'))
  })
})