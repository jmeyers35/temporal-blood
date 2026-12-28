# /// script
# requires-python = ">=3.10"
# dependencies = ["opentelemetry-proto==1.35.0"]
# ///
"""Receive the worker's shutdown batch and print each history request's execution."""

import gzip
from http.server import BaseHTTPRequestHandler, HTTPServer
import sys

if not __debug__:
    raise SystemExit("OTLP verification requires Python assertions")

from opentelemetry.proto.collector.trace.v1.trace_service_pb2 import ExportTraceServiceRequest
from opentelemetry.proto.trace.v1.trace_pb2 import Status


class Collector(BaseHTTPRequestHandler):
    timeout = 5

    def do_POST(self):
        assert self.path == "/v1/traces"
        assert self.headers.get_content_type() == "application/x-protobuf"
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.headers.get("Content-Encoding") == "gzip":
            body = gzip.decompress(body)
        self.server.batch = ExportTraceServiceRequest.FromString(body)
        self.send_response(200)
        self.send_header("Content-Type", "application/x-protobuf")
        self.send_header("Content-Length", "0")
        self.end_headers()


def attributes(record):
    return {field.key: field.value.string_value for field in record.attributes}


def verify(batch, queue):
    (resource,) = batch.resource_spans
    assert attributes(resource.resource)["service.name"] == "temporal-blood"
    spans = [span for group in resource.scope_spans if group.scope.name == "temporal" for span in group.spans]
    by_id = {(s.trace_id, s.span_id): s for s in spans}
    assert spans and len(by_id) == len(spans)
    tasks = [s for s in spans if s.name == "temporal.workflow_task"]
    assert tasks and len({s.trace_id for s in tasks}) == len(tasks)
    print("tasks", len(tasks))
    for span in spans:
        assert len(span.trace_id) == 16 and any(span.trace_id)
        assert len(span.span_id) == 8 and any(span.span_id)
        assert span.status.code == Status.STATUS_CODE_OK
        assert 0 < span.start_time_unix_nano <= span.end_time_unix_nano
        if span.name == "temporal.workflow_task":
            assert not span.parent_span_id
            assert attributes(span)["temporal.task_queue"] == queue
            assert attributes(span)["temporal.namespace"] == "default"
        elif span.name == "temporal.get_workflow_execution_history":
            parent = by_id[span.trace_id, span.parent_span_id]
            assert parent.name == "temporal.workflow_task"
            fields = attributes(span)
            print(fields["temporal.workflow_id"], fields["temporal.run_id"])


if __name__ == "__main__":
    with HTTPServer(("127.0.0.1", 0), Collector) as server:
        server.timeout = 60
        print(server.server_port, flush=True)
        server.handle_request()
        if not hasattr(server, "batch"):
            raise SystemExit("missing OTLP trace batch")
        verify(server.batch, sys.argv[1])
