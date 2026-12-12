import { render, screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter } from 'react-router-dom'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import Dashboard from '../pages/Dashboard'
import { useAuth } from '../context/useAuth'

vi.mock('../context/useAuth')

const dashboardService = vi.hoisted(() => ({ getDashboardSummary: vi.fn() }))
vi.mock('../services/dashboardService', () => dashboardService)

const summary = (overrides = {}) => ({
  tasks: { total: 4, pending: 3, inProgress: 1, completed: 0 },
  today: [{ _id: 't1', title: 'Today task', status: 'Pending', dueDateTime: '2026-10-11T09:00:00.000Z' }],
  upcoming: [{ _id: 't2', title: 'Upcoming task', status: 'In Progress', dueDateTime: '2026-10-14T09:00:00.000Z' }],
  recent: [{ _id: 't3', title: 'Recent task', status: 'Pending', dueDateTime: null }],
  todoLists: [{ _id: 'l1', name: 'Shopping', progress: { completed: 1, total: 4 } }],
  ...overrides,
})

const ok = (data) => ({ data: { success: true, data, error: null, message: 'ok' } })

const renderDashboard = () => render(<MemoryRouter><Dashboard /></MemoryRouter>)

// "Pending" is both a metric label (<p>) and a task status badge (<span>), so scope to the label.
const metricValueFor = (label) => screen.getByText(label, { selector: 'p' }).closest('div').textContent

describe('Dashboard', () => {
  beforeEach(() => {
    useAuth.mockReturnValue({ user: { name: 'Ada Lovelace', email: 'ada@example.com' } })
    dashboardService.getDashboardSummary.mockResolvedValue(ok(summary()))
  })

  it('greets the user and shows the task totals from the API', async () => {
    renderDashboard()
    expect(await screen.findByRole('heading', { name: /Good morning, Ada\./ })).toBeInTheDocument()
    expect(metricValueFor('Total scheduled')).toContain('4')
    expect(metricValueFor('Pending')).toContain('3')
    expect(metricValueFor('In progress')).toContain('1')
  })

  it('renders today, upcoming, recent tasks and list progress', async () => {
    renderDashboard()
    expect(await screen.findByText('Today task')).toBeInTheDocument()
    expect(screen.getByText('Upcoming task')).toBeInTheDocument()
    expect(screen.getByText('Recent task')).toBeInTheDocument()
    expect(screen.getByText('Shopping')).toBeInTheDocument()
    expect(screen.getByText('1/4')).toBeInTheDocument()
  })

  it('shows empty states for a brand new account', async () => {
    dashboardService.getDashboardSummary.mockResolvedValue(ok(summary({ today: [], upcoming: [], recent: [], todoLists: [], tasks: { total: 0, pending: 0, inProgress: 0, completed: 0 } })))
    renderDashboard()
    expect(await screen.findByText('No scheduled tasks today.')).toBeInTheDocument()
    expect(screen.getByText('Nothing upcoming yet.')).toBeInTheDocument()
    expect(screen.getByText('Your recent tasks will appear here.')).toBeInTheDocument()
  })

  it('renders a helpful message when no deadline is set', async () => {
    renderDashboard()
    expect(await screen.findAllByText('No deadline set')).not.toHaveLength(0)
  })

  it('surfaces the server error and retries on demand', async () => {
    dashboardService.getDashboardSummary.mockRejectedValueOnce({ response: { data: { error: { message: 'Dashboard unavailable.' } } } })
    renderDashboard()

    expect(await screen.findByRole('alert')).toHaveTextContent('Dashboard unavailable.')
    dashboardService.getDashboardSummary.mockResolvedValue(ok(summary()))
    await userEvent.click(screen.getByRole('button', { name: 'Retry' }))

    expect(await screen.findByText('Today task')).toBeInTheDocument()
  })

  it('falls back to a generic message when the error has no server text', async () => {
    dashboardService.getDashboardSummary.mockRejectedValue(new Error('network'))
    renderDashboard()
    expect(await screen.findByRole('alert')).toHaveTextContent('Dashboard data could not be loaded.')
  })

  it('requests the summary exactly once on mount', async () => {
    renderDashboard()
    await waitFor(() => expect(screen.getByText('Today task')).toBeInTheDocument())
    expect(dashboardService.getDashboardSummary).toHaveBeenCalledTimes(1)
    expect(dashboardService.getDashboardSummary).toHaveBeenCalledWith(expect.any(String))
  })
})