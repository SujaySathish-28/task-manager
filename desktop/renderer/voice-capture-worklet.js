class VoiceCaptureProcessor extends AudioWorkletProcessor {
  constructor() {
    super()
    this.buffer = new Float32Array(4096)
    this.offset = 0
  }

  process(inputs) {
    const channel = inputs[0]?.[0]
    if (!channel) return true

    let index = 0
    while (index < channel.length) {
      const available = this.buffer.length - this.offset
      const copy = Math.min(available, channel.length - index)
      this.buffer.set(channel.subarray(index, index + copy), this.offset)
      this.offset += copy
      index += copy
      if (this.offset === this.buffer.length) {
        this.port.postMessage(this.buffer.slice(0))
        this.offset = 0
      }
    }
    return true
  }
}

registerProcessor('taskflow-voice-capture', VoiceCaptureProcessor)
