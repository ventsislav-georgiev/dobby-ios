package org.videolan;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedList;
import java.util.List;

/**
 * #924: the disc file copies of one session (LazyDiscCopy, DiscVfs) run side by side, one copy per file. On a disc
 * held as separate files (a BDMV folder, one link per file) each small file costs a round trip (~45 ms on the Mac
 * harness, ~300 ms on a Shield), so an Xlet reading 44 playlists or 21 data files one after the other waited for
 * each in turn. Here a copy of one file never waits for a copy of another; a second copy of a file in flight waits
 * until that copy is complete (the copy is a .part file renamed into place, so a reader sees all of it or nothing),
 * then runs its own (whose check finds the file there). {@link #prefetch} copies files in the background,
 * {@link #threads} at a time; {@link #runAll} copies a list on as many threads and returns when all are done.
 * {@link #stop} ends the queue and returns once every copy in flight is done, so the disc can close under no reader.
 * Pure Java: the app's tests compile it.
 */
public final class DiscCopyGate {
    /** One copy of {@code key} (a disc file's relative path); its result is the caller's. */
    public interface Copy {
        boolean copy(String key);
    }

    private final String name;
    private final int threads;
    private final HashSet<String> inflight = new HashSet<String>();
    private final LinkedList<Object[]> queue = new LinkedList<Object[]>();
    private int workers;
    private boolean stopped;

    /** {@code threads}: the copies {@link #prefetch} and {@link #runAll} run at once (at least 1). */
    public DiscCopyGate(String name, int threads) {
        this.name = name;
        this.threads = Math.max(1, threads);
    }

    public int threads() {
        return threads;
    }

    public synchronized boolean stopped() {
        return stopped;
    }

    /** Runs {@code c} for {@code key} unless stopped; one at a time per key (a copy in flight is waited for first). */
    public boolean run(String key, Copy c) {
        synchronized (this) {
            boolean interrupted = false;
            while (inflight.contains(key)) {
                try {
                    wait();
                } catch (InterruptedException e) {
                    interrupted = true; // a reader never goes on to a file still being copied
                }
            }
            if (interrupted)
                Thread.currentThread().interrupt();
            if (stopped)
                return false;
            inflight.add(key);
        }
        try {
            return c.copy(key);
        } finally {
            synchronized (this) {
                inflight.remove(key);
                notifyAll();
            }
        }
    }

    /** Runs {@code c} for each key, {@link #threads} at a time (this thread one of them); returns when all are done. */
    public void runAll(final List<String> keys, final Copy c) {
        int n = Math.min(threads, keys.size());
        final int[] next = new int[1];
        Runnable each = new Runnable() {
            public void run() {
                while (true) {
                    String key;
                    synchronized (next) {
                        if (next[0] >= keys.size())
                            return;
                        key = keys.get(next[0]++);
                    }
                    DiscCopyGate.this.run(key, c);
                }
            }
        };
        List<Thread> helpers = new ArrayList<Thread>();
        for (int t = 1; t < n; t++) {
            Thread h = new Thread(each, name + "-" + t);
            h.setDaemon(true);
            helpers.add(h);
            h.start();
        }
        each.run();
        boolean interrupted = false;
        for (int t = 0; t < helpers.size(); t++) {
            while (helpers.get(t).isAlive()) {
                try {
                    helpers.get(t).join();
                } catch (InterruptedException e) {
                    interrupted = true;
                }
            }
        }
        if (interrupted)
            Thread.currentThread().interrupt();
    }

    /** Queues {@code c} for each key in the background, {@link #threads} at a time, in order. */
    public synchronized void prefetch(List<String> keys, Copy c) {
        if (stopped)
            return;
        for (int i = 0; i < keys.size(); i++)
            queue.add(new Object[] { keys.get(i), c });
        while (workers < threads && workers < queue.size()) {
            workers++;
            Thread w = new Thread(new Runnable() {
                public void run() {
                    work();
                }
            }, name + "-prefetch-" + workers);
            w.setDaemon(true);
            w.start();
        }
    }

    private void work() {
        while (true) {
            Object[] job;
            synchronized (this) {
                if (stopped || queue.isEmpty()) {
                    workers--;
                    notifyAll();
                    return;
                }
                job = queue.removeFirst();
            }
            try {
                run((String) job[0], (Copy) job[1]);
            } catch (RuntimeException e) {
                // a failed background copy leaves the file to the reader's own copy
            }
        }
    }

    /** Ends the copies: none starts after this; returns once every copy in flight is done. */
    public synchronized void stop() {
        stopped = true;
        queue.clear();
        boolean interrupted = false;
        while (!inflight.isEmpty() || workers > 0) {
            try {
                wait();
            } catch (InterruptedException e) {
                interrupted = true;
            }
        }
        if (interrupted)
            Thread.currentThread().interrupt();
    }
}
