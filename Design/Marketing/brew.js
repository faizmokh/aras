const get = selector => document.querySelector(selector)
const dialog = get('dialog')
if (dialog) {
  get('.alternative').onclick = () => dialog.showModal()
  get('.close').onclick = () => dialog.close()
}
const options = document.querySelectorAll('.selector button')
options.forEach(option => {
  option.onclick = () => {
    for (const button of options) {
      const selected = option === button
      button.setAttribute('aria-pressed', selected)
      document.getElementById(button.getAttribute('aria-controls')).hidden = !selected
    }
  }
})
let reset
get('.copy').onclick = async event => {
  const button = event.currentTarget
  const code = get('.command code')
  const feedback = get('.feedback')
  clearTimeout(reset)
  try {
    await navigator.clipboard.writeText(code.textContent)
    button.classList.add('ok')
    feedback.textContent = 'Copied'
  } catch {
    window.getSelection().selectAllChildren(code)
    feedback.textContent = 'Press ⌘C to copy'
  }
  reset = setTimeout(() => {
    feedback.textContent = ''
    button.classList.remove('ok')
  }, 2000)
}
