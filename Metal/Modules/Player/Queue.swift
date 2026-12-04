extension Engine {
    package func rebuildShuffleOrder(count: Int, preservePlayed: Bool) {
        guard count > 0 else { return }
        if preservePlayed, let index = index, index >= 0, index < count {
            shuffleOrder = Array(0...index) + Array((index + 1)..<count).shuffled()
            shufflePosition = index
            return
        }

        var indices = Array(0..<count)
        if let currentIdx = index, currentIdx < count {
            indices.remove(at: currentIdx)
            indices.shuffle()
            shuffleOrder = [currentIdx] + indices
            shufflePosition = 0
        } else {
            indices.shuffle()
            shuffleOrder = indices
            shufflePosition = 0
        }
    }

    package func previous(in queue: [Item]) -> Item? {
        guard !queue.isEmpty else { return nil }
        if shuffle {
            guard !shuffleOrder.isEmpty else { return nil }
            if shufflePosition > 0 {
                let idx = shuffleOrder[shufflePosition - 1]
                if idx < queue.count { return queue[idx] }
            } else if repeats && shuffleOrder.count > 1 {
                let idx = shuffleOrder[shuffleOrder.count - 1]
                if idx < queue.count { return queue[idx] }
            }
            return nil
        } else {
            guard let idx = index else { return nil }
            if idx > 0 && idx - 1 < queue.count {
                return queue[idx - 1]
            } else if repeats && queue.count > 1 {
                return queue[queue.count - 1]
            }
            return nil
        }
    }

    package func next(in queue: [Item]) -> Item? {
        guard !queue.isEmpty else { return nil }
        if shuffle {
            guard !shuffleOrder.isEmpty else { return nil }
            if shufflePosition < shuffleOrder.count - 1 {
                let idx = shuffleOrder[shufflePosition + 1]
                if idx < queue.count { return queue[idx] }
            } else if repeats && shuffleOrder.count > 1 {
                let idx = shuffleOrder[0]
                if idx < queue.count { return queue[idx] }
            }
            return nil
        } else {
            guard let idx = index else {
                return queue.first
            }
            if idx < queue.count - 1 {
                return queue[idx + 1]
            } else if repeats && queue.count > 1 {
                return queue[0]
            }
            return nil
        }
    }

    package func afterNext(in queue: [Item]) -> Item? {
        guard !queue.isEmpty else { return nil }
        if shuffle {
            guard !shuffleOrder.isEmpty else { return nil }
            if shufflePosition < shuffleOrder.count - 2 {
                let idx = shuffleOrder[shufflePosition + 2]
                if idx < queue.count { return queue[idx] }
            } else if repeats && queue.count >= 2 {
                let wrappedPos = (shufflePosition + 2) % shuffleOrder.count
                let idx = shuffleOrder[wrappedPos]
                if idx < queue.count { return queue[idx] }
            }
            return nil
        } else {
            guard let idx = index else { return nil }
            if idx < queue.count - 2 {
                return queue[idx + 2]
            } else if repeats && queue.count >= 2 {
                let wrappedIdx = (idx + 2) % queue.count
                return queue[wrappedIdx]
            }
            return nil
        }
    }

    package func beforePrevious(in queue: [Item]) -> Item? {
        guard !queue.isEmpty else { return nil }
        if shuffle {
            guard !shuffleOrder.isEmpty else { return nil }
            if shufflePosition >= 2 {
                let idx = shuffleOrder[shufflePosition - 2]
                if idx < queue.count { return queue[idx] }
            } else if repeats && queue.count >= 2 {
                let wrappedPos = (shufflePosition - 2 + shuffleOrder.count) % shuffleOrder.count
                let idx = shuffleOrder[wrappedPos]
                if idx < queue.count { return queue[idx] }
            }
            return nil
        } else {
            guard let idx = index else { return nil }
            if idx >= 2 && idx - 2 < queue.count {
                return queue[idx - 2]
            } else if repeats && queue.count >= 2 {
                let wrappedIdx = (idx - 2 + queue.count) % queue.count
                return queue[wrappedIdx]
            }
            return nil
        }
    }
}
