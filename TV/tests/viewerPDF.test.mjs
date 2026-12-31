import test from 'node:test'
import assert from 'node:assert/strict'
import './setup.mjs'
import '../src/viewerPDF.js'
import { openBook } from '../src/viewerBooks.js'

// A blank one-page PDF with no text, fonts, or images.
function pdf() {
  const objects = ['<< /Type /Catalog /Pages 2 0 R >>', '<< /Type /Pages /Kids [3 0 R] /Count 1 >>', '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 250 380] /Resources <<>> >>']
  let file = '%PDF-1.4\n', offsets = ''
  objects.forEach((body, i) => {
    offsets += String(file.length).padStart(10, '0') + ' 00000 n \n'
    file += (i + 1) + ' 0 obj\n' + body + '\nendobj\n'
  })
  file += 'xref\n0 4\n0000000000 65535 f \n' + offsets + 'trailer\n<< /Size 4 /Root 1 0 R >>\nstartxref\n' + file.length + '\n%%EOF'
  return new TextEncoder().encode(file)
}

test('the packaged PDF reader draws a bounded image at the original aspect ratio', async () => {
  let pixels
  const create = document.createElement
  document.createElement = (name) => {
    const el = create(name)
    if (name === 'canvas') el.getContext = () => ({
      createImageData: (w, h) => ({ data: new Uint8ClampedArray(w * h * 4) }),
      putImageData: ({ data }) => { pixels = data },
    })
    return el
  }
  const book = await openBook(pdf())
  try {
    assert.equal(book.count, 1)
    const page = await book.page(0)
    assert.equal(pixels.length, page.width * page.height * 4)
    assert.ok(page.width * page.height <= 4000000)
    assert.ok(Math.abs(page.width / page.height - 250 / 380) < 0.001)
    assert.deepEqual(Array.from(pixels.slice(0, 4)), [255, 255, 255, 255])
  } finally { document.createElement = create; book.close() }
})
