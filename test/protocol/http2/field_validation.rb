# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "protocol/http2/connection_context"

describe Protocol::HTTP2::Stream do
	include_context Protocol::HTTP2::ConnectionContext
	
	def before
		client.open!
		server.open!
		
		super
	end
	
	let(:request) {[[":method", "GET"], [":scheme", "https"], [":authority", "localhost"], [":path", "/"]]}
	
	# Send headers from a new client stream, and return the fields decoded by the server, or the error code of the stream reset it sent back.
	def exchange(fields, flags = Protocol::HTTP2::END_STREAM)
		stream = client.create_stream
		stream.send_headers(fields, flags)
		
		server_stream = server.create_stream(stream.id)
		received = nil
		
		mock(server_stream) do |wrapper|
			wrapper.wrap(:process_headers) do |original, frame|
				received = original.call(frame)
			end
		end
		
		server.read_frame
		
		if server_stream.state == :closed
			frame = client.read_frame
			expect(frame).to be_a(Protocol::HTTP2::ResetStreamFrame)
			
			return frame.unpack
		end
		
		return received
	end
	
	with "field names" do
		[
			"Host",
			"x-Custom",
			"hoſt",
			"x-real-ıp",
			"x\xFFy".b,
			"x custom",
			"x:custom",
			"x\tcustom",
			"",
		].each do |name|
			it "rejects #{name.inspect}", unique: name.unpack1("H*") do
				expect(exchange(request + [[name, "value"]])).to be == Protocol::HTTP2::STREAM_CLOSED
			end
		end
		
		it "accepts pseudo-header fields and token characters" do
			fields = request + [["x-custom_name.v2~!#$%&'*+^`|", "value"]]
			
			expect(exchange(fields)).to be == fields
		end
	end
	
	with "connection-specific fields" do
		["connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade"].each do |name|
			it "rejects #{name}" do
				expect(exchange(request + [[name, "value"]])).to be == Protocol::HTTP2::STREAM_CLOSED
			end
		end
		
		it "rejects te with a value other than trailers" do
			expect(exchange(request + [["te", "gzip"]])).to be == Protocol::HTTP2::STREAM_CLOSED
		end
		
		it "accepts te: trailers" do
			fields = request + [["te", "trailers"]]
			
			expect(exchange(fields)).to be == fields
		end
	end
	
	with "field values" do
		["a\0b", "a\rb", "a\nb"].each do |value|
			it "rejects #{value.inspect}", unique: value.unpack1("H*") do
				expect(exchange(request + [["x-custom", value]])).to be == Protocol::HTTP2::STREAM_CLOSED
			end
		end
		
		it "removes leading and trailing whitespace" do
			expect(exchange(request + [["x-custom", " \t value \t "]])).to be == request + [["x-custom", "value"]]
		end
		
		it "does not remove whitespace from pseudo-header values" do
			fields = [[":method", "GET"], [":scheme", "https"], [":authority", "localhost"], [":path", "/ "]]
			
			expect(exchange(fields)).to be == fields
		end
		
		it "preserves whitespace within the value, and other bytes" do
			value = "a \t b\xFF\v".b
			name, received = exchange(request + [["x-custom", value]]).last
			
			expect(name).to be == "x-custom"
			# HPACK decodes strings as UTF-8, so compare the bytes:
			expect(received.b).to be == value
		end
		
		it "does not modify strings in the HPACK dynamic table" do
			expect(exchange(request + [["x-custom", " value "]]).last).to be == ["x-custom", "value"]
			
			# The second request refers to the same entry in the dynamic table:
			expect(exchange(request + [["x-custom", " value "]]).last).to be == ["x-custom", "value"]
		end
	end
	
	it "keeps the HPACK state in sync after rejecting a header block" do
		expect(exchange(request + [["x-custom", "value"], ["Invalid", "value"]])).to be == Protocol::HTTP2::STREAM_CLOSED
		
		# The connection is still usable, and the decoder has the entries from the rejected block:
		expect(exchange(request + [["x-custom", "value"]])).to be == request + [["x-custom", "value"]]
	end
	
	it "treats an invalid push promise as a connection error" do
		stream = client.create_stream
		stream.send_headers(request, Protocol::HTTP2::END_STREAM)
		
		server_stream = server.create_stream(stream.id)
		server.read_frame
		
		server_stream.send_push_promise([[":method", "GET"], [":scheme", "https"], [":authority", "localhost"], [":path", "/style.css"], ["Invalid", "value"]])
		
		expect do
			client.read_frame
		end.to raise_exception(Protocol::HTTP2::ProtocolError, message: be =~ /Invalid field name/).and(
			have_attributes(code: be == Protocol::HTTP2::PROTOCOL_ERROR)
		)
	end
	
	it "rejects invalid trailers" do
		stream = client.create_stream
		stream.send_headers(request)
		
		server_stream = server.create_stream(stream.id)
		server.read_frame
		expect(server_stream.state).to be == :open
		
		stream.send_headers([["Invalid", "value"]], Protocol::HTTP2::END_STREAM)
		server.read_frame
		expect(server_stream.state).to be == :closed
		
		# Only read the reset frame if the stream was reset, so that a failure doesn't block:
		if server_stream.state == :closed
			frame = client.read_frame
			expect(frame).to be_a(Protocol::HTTP2::ResetStreamFrame)
			expect(frame.unpack).to be == Protocol::HTTP2::STREAM_CLOSED
		end
	end
end
