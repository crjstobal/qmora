#!/bin/sh
# Starts the server in the background, runs the client, then stops the server.
./server &
SERVER=$!
./client
kill $SERVER
