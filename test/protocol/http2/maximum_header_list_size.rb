# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "protocol/http2/connection_context"

describe Protocol::HTTP2::Connection do
	include_context Protocol::HTTP2::ConnectionContext
	
	let(:limit) {Protocol::HTTP2::PendingSettings::DEFAULT_MAXIMUM_HEADER_LIST_SIZE}
	let(:request) {[[":method", "GET"], [":scheme", "https"], [":authority", "localhost"], [":path", "/"]]}
	
	# The size of each field is 1 + 1000 + 32 bytes, so the limit is exceeded by the 32nd. After the first, each is only one byte when compressed:
	let(:large_headers) {[["a", "x" * 1000]] * 32}
	
	def before
		client.open!
		server.open!
		
		super
	end
	
	# Request headers of exactly the specified size, as defined by RFC 9113 Section 6.5.2.
	def request_of(size)
		headers = request + large_headers.first(1) * (size / 1033 - 1)
		remaining = size - headers.sum{|name, value| name.bytesize + value.bytesize + 32}
		
		return headers + [["b", "x" * (remaining - 33)]]
	end
	
	def receive(headers)
		stream = client.create_stream
		stream.send_headers(headers, Protocol::HTTP2::END_STREAM)
		server.read_frame
		
		return server.streams[stream.id]
	end
	
	it "accepts headers which are exactly the limit" do
		expect(receive(request_of(limit)).state).to be == :half_closed_remote
	end
	
	it "closes the connection if the headers are larger than the limit" do
		expect{receive(request_of(limit + 1))}.to raise_exception(Protocol::HPACK::ListSizeError)
		expect(server).to be(:closed?)
		
		# The client is told the reason:
		sockets.last.close
		expect{client.read_frame}.to raise_exception(Protocol::HTTP2::GoawayError, message: be =~ /exceeds limit 32768/).and(have_attributes(code: be == Protocol::HTTP2::Error::COMPRESSION_ERROR))
	end
	
	it "limits a small frame which refers to a large field many times" do
		client.create_stream.send_headers(request + large_headers * 100, Protocol::HTTP2::END_STREAM)
		
		expect{server.read_frame{|frame| expect(frame.length).to be < 8 * 1024}}.to raise_exception(Protocol::HPACK::ListSizeError)
	end
	
	it "limits trailers separately" do
		2.times do |i|
			stream = client.create_stream
			stream.send_headers(request + large_headers.first(20))
			server.read_frame
			
			if i == 0
				stream.send_headers(large_headers.first(20), Protocol::HTTP2::END_STREAM)
				server.read_frame
				
				expect(server.streams[stream.id].state).to be == :half_closed_remote
			else
				stream.send_headers(large_headers, Protocol::HTTP2::END_STREAM)
				
				expect{server.read_frame}.to raise_exception(Protocol::HPACK::ListSizeError)
			end
		end
	end
	
	it "limits response headers" do
		receive(request).send_headers([[":status", "200"]] + large_headers)
		
		expect{client.read_frame}.to raise_exception(Protocol::HPACK::ListSizeError)
		expect(client).to be(:closed?)
	end
	
	with "a limit specified by the settings" do
		def before
			super
			
			server.send_settings({Protocol::HTTP2::Settings::MAXIMUM_HEADER_LIST_SIZE => limit})
			
			# The client hasn't acknowledged the settings:
			expect(server.local_settings.maximum_header_list_size).to be == 0xFFFFFFFF
		end
		
		with "a larger limit" do
			let(:limit) {64 * 1024}
			
			it "applies before it is acknowledged" do
				expect(receive(request_of(limit)).state).to be == :half_closed_remote
				expect{receive(request_of(limit + 1))}.to raise_exception(Protocol::HPACK::ListSizeError)
			end
		end
		
		with "a smaller limit" do
			let(:limit) {16 * 1024}
			
			it "applies before it is acknowledged" do
				expect(receive(request_of(limit)).state).to be == :half_closed_remote
				expect{receive(request_of(limit + 1))}.to raise_exception(Protocol::HPACK::ListSizeError)
			end
		end
	end
end
