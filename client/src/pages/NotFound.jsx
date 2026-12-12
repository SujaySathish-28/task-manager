import { Link } from 'react-router-dom'

function NotFound() { return <section className="mx-auto max-w-xl px-5 py-24 text-center"><p className="text-sm font-bold uppercase tracking-[0.16em] text-[#6d9180]">404</p><h1 className="mt-3 text-4xl font-bold">That page is not here.</h1><p className="mt-4 text-[#718279]">The view you requested does not exist yet.</p><Link to="/" className="mt-8 inline-flex rounded-xl bg-[#175c45] px-4 py-3 text-sm font-bold text-white">Back to overview</Link></section> }
export default NotFound