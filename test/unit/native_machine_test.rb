# frozen_string_literal: true

# Where the C evaluation loop exists (the mruby builds), it must behave
# exactly like the Ruby one: same output, same errors, same step counts.
NATIVE_INPUTS = [
  'sum [1..2000]', 'let fib :: Int -> Int; fib n = if n < 2 then n else fib (n-1) + fib (n-2) in fib 15',
  'take 5 (map show [1..])', 'let x = x + 1 in x :: Int', '2^100 + 1', 'words "a b  c"', '[1, 2, undefined]',
  'maxBound + 1 :: Int', '(9223372036854775807 :: Integer) + 1', 'foldr (\\x acc -> x : take 2 acc) [] [1..]',
  'zip [1..] "abc"', 'show (Just (-1.5))', 'read "[(1,True)]" :: [(Int,Bool)]', 'map (`div` 0) [1]',
  'let xs = 1 : map (*2) xs in xs !! 70', 'length (filter even [1..3000])', 'sort [3,1,2]',
  'fromIntegral (3 :: Int) / 2', 'mapM_ print [1,2]', 'error "boom"', 'concatMap show [1..30]'
].freeze

def native_run(native)
  Rhci::VM::Machine.native = native
  out = RT::FakeIO.new
  s = Rhci::Session.new(stdout: out)
  results = NATIVE_INPUTS.map do |i|
    before = s.steps
    r = s.eval(i)
    [i, r.status, r.message, s.steps - before]
  end
  [out.written, results]
ensure
  Rhci::VM::Machine.native = true
end

RT.suite 'native machine' do
  RT.test 'the C loop agrees with the Ruby loop' do
    next unless Rhci::VM::Machine::NATIVE

    ruby_out, ruby_res = native_run(false)
    c_out, c_res = native_run(true)
    RT.eq ruby_out, c_out
    ruby_res.each_with_index { |r, i| RT.eq r, c_res[i] }
  end

  # The C loop's frame stack once defeated mruby's incremental collector
  # (see stack_push in machine.c): the mark phase never ended, so a loop's
  # garbage was never freed, about 80 bytes a step. Linux only (VmRSS).
  RT.test 'the C loop lets the collector free a long loop\'s garbage' do
    next unless Rhci::VM::Machine::NATIVE && File.exist?('/proc/self/status')

    s = Rhci::Session.new(stdout: RT::FakeIO.new)
    s.eval('1')
    rss = lambda do
      line = File.open('/proc/self/status') { |f| f.read }.split("\n").find { |l| l.start_with?('VmRSS:') }
      line.split(' ')[1].to_i / 1024
    end
    before = rss.call
    r = s.eval('let go :: Int -> Int; go n = if n == 0 then 0 else go (n - 1) in go 2000000')
    RT.eq :ok, r.status
    grew = rss.call - before
    RT.ok grew < 60, "RSS grew by #{grew} MB over 2 million steps"
  end
end
