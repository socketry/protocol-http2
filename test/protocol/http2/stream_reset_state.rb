# frozen_string_literal: true

# Released under the MIT License.
# Copyright, 2026, by Samuel Williams.

require "protocol/http2/connection_context"

# A stream can be reset while it is processing a frame, e.g. because the headers are malformed. The stream must then remain closed.
describe Protocol::HTTP2::Stream do
	include_context Protocol::HTTP2::ConnectionContext
	
	def before
		client.open!
		server.open!
		
		super
	end
	
	let(:request) {[[":method", "POST"], [":scheme", "https"], [":authority", "localhost"], [":path", "/"]]}
	let(:stream) {client.create_stream}
	let(:server_stream) {server.create_stream(stream.id)}
	
	# Reset the given stream when it processes a frame, and count how many times it is closed.
	def reset_during(target, method)
		closed = []
		
		mock(target) do |wrapper|
			wrapper.wrap(method) do |original, frame|
				original.call(frame)
				target.send_reset_stream(Protocol::HTTP2::Error::PROTOCOL_ERROR)
			end
			
			wrapper.wrap(:closed) do |original, error|
				closed << error
				original.call(error)
			end
		end
		
		return closed
	end
	
	it "remains closed if reset while processing trailers in the open state" do
		stream.send_headers(request)
		server_stream
		server.read_frame
		expect(server_stream.state).to be == :open
		
		closed = reset_during(server_stream, :process_headers)
		stream.send_headers([["x-trailer", "value"]], Protocol::HTTP2::END_STREAM)
		server.read_frame
		
		expect(server_stream.state).to be == :closed
		expect(closed.size).to be == 1
		expect(server.streams).to be(:empty?)
		
		# The application can't send a response on the closed stream:
		expect(server_stream).not.to be(:send_headers?)
	end
	
	it "is only closed once if reset while processing trailers in the half closed (local) state" do
		stream.send_headers(request, Protocol::HTTP2::END_STREAM)
		server_stream
		server.read_frame
		server_stream.send_headers([[":status", "200"]])
		client.read_frame
		expect(stream.state).to be == :half_closed_local
		
		closed = reset_during(stream, :process_headers)
		server_stream.send_headers([["x-trailer", "value"]], Protocol::HTTP2::END_STREAM)
		client.read_frame
		
		expect(stream.state).to be == :closed
		expect(closed.size).to be == 1
	end
	
	it "is only closed once if reset while processing data in the half closed (local) state" do
		stream.send_headers(request, Protocol::HTTP2::END_STREAM)
		server_stream
		server.read_frame
		server_stream.send_headers([[":status", "200"]])
		client.read_frame
		
		closed = reset_during(stream, :process_data)
		server_stream.send_data("Hello", Protocol::HTTP2::END_STREAM)
		client.read_frame
		
		expect(stream.state).to be == :closed
		expect(closed.size).to be == 1
	end
	
	it "remains closed if reset while processing data in the open state" do
		stream.send_headers(request)
		server_stream
		server.read_frame
		
		closed = reset_during(server_stream, :process_data)
		stream.send_data("Hello", Protocol::HTTP2::END_STREAM)
		server.read_frame
		
		expect(server_stream.state).to be == :closed
		expect(closed.size).to be == 1
	end
end
