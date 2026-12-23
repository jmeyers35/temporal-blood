import { createSecureServer, connect } from 'node:http2'
import { readFileSync, writeFileSync } from 'node:fs'

const [directory, port] = process.argv.slice(2)
const read = name => readFileSync(`${directory}/${name}`)
const server = createSecureServer({
  cert: read('server.pem'),
  key: read('server.key'),
  ca: read('root.pem'),
  requestCert: true,
  rejectUnauthorized: true,
})
const upstream = connect(`http://127.0.0.1:${port}`)
let attempts = 0
server.on('stream', (stream, headers) => {
  const socket = stream.session.socket
  if (!socket.authorized || socket.getPeerCertificate().subject.CN !== 'blood-client' ||
      socket.servername !== 'temporal.test' || headers[':scheme'] !== 'https' ||
      headers['temporal-namespace'] !== 'default' || !headers['grpc-timeout'] ||
      headers[':path'] !== '/temporal.api.workflowservice.v1.WorkflowService/CountWorkflowExecutions') {
    throw Error('unexpected mTLS request')
  }
  if (headers.authorization !== 'Bearer test-token') {
    stream.respond({ ':status': 200, 'content-type': 'application/grpc', 'grpc-status': '16' }, { endStream: true })
    return
  }
  const scope = headers['x-blood-client']
  if (scope !== (attempts < 2 ? 'scoped' : 'example')) throw Error('wrong RPC metadata')
  if (++attempts === 1) {
    stream.respond({ ':status': 200, 'content-type': 'application/grpc', 'grpc-status': '14' }, { endStream: true })
    return
  }
  const call = upstream.request({
    ':path': headers[':path'],
    ':method': 'POST',
    'content-type': 'application/grpc',
    te: 'trailers',
  })
  call.on('response', head => stream.respond(head, { waitForTrailers: true }))
  call.on('trailers', trailers => stream.once('wantTrailers', () => stream.sendTrailers(trailers)))
  call.pipe(stream)
  stream.pipe(call)
})
server.listen(0, '127.0.0.1', () => writeFileSync(`${directory}/port`, String(server.address().port)))
