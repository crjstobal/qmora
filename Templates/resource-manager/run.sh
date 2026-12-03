#!/bin/sh
# Starts the resource manager, then uses /dev/qmora with ordinary shell commands.
./qmora_dev &
DRIVER=$!
sleep 1
echo '$ ls -l /dev/qmora'
ls -l /dev/qmora
echo '$ cat /dev/qmora'
cat /dev/qmora
echo '$ echo "Hi from the shell" > /dev/qmora'
echo "Hi from the shell" > /dev/qmora
echo '$ cat /dev/qmora'
cat /dev/qmora
kill $DRIVER
sleep 0.2
echo '$ ls /dev/qmora   (after stopping the driver)'
ls /dev/qmora 2>&1 || echo "(gone: the device lived only as long as its process)"
