// Loaded only for a PDF. A TV app can load scripts beside its page, but not fetch a separate wasm file there.
import { PDFiumLibrary } from '@hyzyla/pdfium/inline'

window.viewerPDF = async (bytes) => {
  const library = await PDFiumLibrary.init({ disableBase64Warning: true })
  let book
  const close = () => { if (book) book.destroy(); library.destroy() }
  try {
    book = await library.loadDocument(bytes)
    return {
      count: book.getPageCount(), close,
      async page(index) {
        const page = book.getPage(index)
        try {
          // Leave enough detail for a closer look without allocating a full poster-sized page.
          const { originalWidth: w, originalHeight: h } = page.getOriginalSize()
          const scale = Math.min(3240 / h, 3840 / w, Math.sqrt(4e6 / (w * h)))
          const { width, height, data } = await page.render({ scale, colorSpace: 'RGBA' })
          const canvas = document.createElement('canvas')
          canvas.width = width
          canvas.height = height
          const pen = canvas.getContext('2d'), picture = pen.createImageData(width, height)
          picture.data.set(data)
          pen.putImageData(picture, 0, 0)
          return canvas
        } finally { page.close() }
      },
    }
  } catch (error) { close(); throw error }
}
