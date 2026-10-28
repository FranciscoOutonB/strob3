// Minimal OSC 1.0 encoder/decoder for Foton (int32, float32, string, true/false; bundles flattened).

function pad(buffer) {
	const extra = (4 - (buffer.length % 4)) % 4
	return extra ? Buffer.concat([buffer, Buffer.alloc(extra)]) : buffer
}

function oscString(text) {
	return pad(Buffer.concat([Buffer.from(String(text), 'utf8'), Buffer.from([0])]))
}

/**
 * @param {string} address
 * @param {Array<{type: 'i'|'f'|'s'|'T'|'F', value?: any}>} args
 */
export function encode(address, args = []) {
	const parts = [oscString(address)]
	let tags = ','
	const payload = []
	for (const arg of args) {
		tags += arg.type
		if (arg.type === 'i') {
			const b = Buffer.alloc(4)
			b.writeInt32BE(Math.round(arg.value))
			payload.push(b)
		} else if (arg.type === 'f') {
			const b = Buffer.alloc(4)
			b.writeFloatBE(Number(arg.value))
			payload.push(b)
		} else if (arg.type === 's') {
			payload.push(oscString(arg.value))
		}
	}
	parts.push(oscString(tags), ...payload)
	return Buffer.concat(parts)
}

function readString(buffer, offset) {
	const end = buffer.indexOf(0, offset)
	if (end < 0) return null
	const text = buffer.toString('utf8', offset, end)
	return { text, next: (end + 4) & ~3 }
}

/** @returns {Array<{address: string, args: Array<number|string|boolean>}>} */
export function decode(buffer) {
	const head = readString(buffer, 0)
	if (!head) return []
	if (head.text === '#bundle') {
		const messages = []
		let i = head.next + 8 // time tag
		while (i + 4 <= buffer.length) {
			const size = buffer.readUInt32BE(i)
			i += 4
			if (size <= 0 || i + size > buffer.length) break
			messages.push(...decode(buffer.subarray(i, i + size)))
			i += size
		}
		return messages
	}
	if (!head.text.startsWith('/')) return []
	const tags = readString(buffer, head.next)
	if (!tags || !tags.text.startsWith(',')) return [{ address: head.text, args: [] }]
	const args = []
	let i = tags.next
	for (const tag of tags.text.slice(1)) {
		if (tag === 'i') {
			if (i + 4 > buffer.length) return []
			args.push(buffer.readInt32BE(i))
			i += 4
		} else if (tag === 'f') {
			if (i + 4 > buffer.length) return []
			args.push(buffer.readFloatBE(i))
			i += 4
		} else if (tag === 's') {
			const s = readString(buffer, i)
			if (!s) return []
			args.push(s.text)
			i = s.next
		} else if (tag === 'T') {
			args.push(true)
		} else if (tag === 'F') {
			args.push(false)
		} else {
			break
		}
	}
	return [{ address: head.text, args }]
}
