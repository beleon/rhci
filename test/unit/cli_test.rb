# frozen_string_literal: true

RT.suite 'CLI' do
  RT.test 'no arguments starts the REPL' do
    o = Rhci::CLI.parse([])
    RT.eq :repl, o.action
    RT.eq [], o.files
  end

  RT.test 'positional arguments are files to load' do
    RT.eq ['A.hs', 'B.hs'], Rhci::CLI.parse(['A.hs', 'B.hs']).files
  end

  RT.test '-c takes EXPR and every remaining argument, flag-like or not' do
    o = Rhci::CLI.parse(['-c', '(+)', '3 :: Double', '-5'])
    RT.eq [:run, :pure, '(+)'], [o.action, o.mode, o.expr]
    RT.eq ['3 :: Double', '-5'], o.args
  end

  RT.test '-x selects IO mode; -i must come before it' do
    o = Rhci::CLI.parse(['-i', '-x', 'getArgs >>= print', 'a'])
    RT.eq [:io, true, ['a']], [o.mode, o.interact, o.args]
  end

  RT.test '-p takes the program text and every remaining argument' do
    o = Rhci::CLI.parse(['-p', "main = getArgs >>= print\n", '-x', 'b'])
    RT.eq [:run, :io, 'main', ['-x', 'b']], [o.action, o.mode, o.expr, o.args]
    RT.eq ["main = getArgs >>= print\n", ['<program>']], [o.source, o.files]
    RT.raises(Rhci::CLI::UsageError) { Rhci::CLI.parse(['-p']) }
    RT.raises(Rhci::CLI::UsageError) { Rhci::CLI.parse(['-i', '-p', 'main = pure ()']) }
    RT.raises(Rhci::CLI::UsageError) { Rhci::CLI.parse(['A.hs', '-p', 'main = pure ()']) }
  end

  RT.test '--max-memory SIZE: K, M, G or bytes; 0 for no limit' do
    RT.eq 512 << 20, Rhci::CLI.parse(['--max-memory', '512M', '-c', '1']).memory
    RT.eq 2 << 30, Rhci::CLI.parse(['--max-memory', '2g', '-c', '1']).memory
    RT.eq 1000, Rhci::CLI.parse(['--max-memory', '1000']).memory
    RT.eq nil, Rhci::CLI.parse(['-c', '1']).memory
    opts = Rhci::CLI.parse(['--max-memory', '0', '-c', '1'])
    RT.eq nil, Rhci::CLI.memory_limit(opts), '0 is no limit'
    opts = Rhci::CLI.parse(['--max-memory', '3G', '-c', '1'])
    RT.eq 3 << 30, Rhci::CLI.memory_limit(opts)
    %w[x 2T M -1 1.5G].each do |bad|
      RT.raises(Rhci::CLI::UsageError) { Rhci::CLI.parse(['--max-memory', bad, '-c', '1']) }
    end
    RT.raises(Rhci::CLI::UsageError) { Rhci::CLI.parse(['--max-memory']) }
    RT.eq ['--max-memory', '1'], Rhci::CLI.parse(['-c', 'e', '--max-memory', '1']).args, 'after -c it is an argument'
  end

  RT.test 'usage errors' do
    RT.raises(Rhci::CLI::UsageError) { Rhci::CLI.parse(['-c']) }
    RT.raises(Rhci::CLI::UsageError) { Rhci::CLI.parse(['-q']) }
    RT.raises(Rhci::CLI::UsageError) { Rhci::CLI.parse(['-i']) }
  end

  RT.test 'main reports usage errors with exit status 2' do
    err = RT::FakeIO.new
    RT.eq 2, Rhci::CLI.main(['-c'], stdin: RT::FakeIO.new, stdout: RT::FakeIO.new, stderr: err)
    RT.ok err.written.include?('-c requires an expression'), err.written
  end

  RT.test 'REPL prompts, quits on :q, and exits 0 on EOF' do
    out = RT::FakeIO.new
    RT.eq 0, Rhci::CLI.main([], stdin: RT::FakeIO.new(":q\n"), stdout: out, stderr: RT::FakeIO.new)
    RT.eq Rhci::CLI::PROMPT, out.written
    RT.eq 0, Rhci::CLI.main([], stdin: RT::FakeIO.new(''), stdout: RT::FakeIO.new, stderr: RT::FakeIO.new)
  end

  RT.test '-c prints a String result raw' do
    out = RT::FakeIO.new
    RT.eq 0, Rhci::CLI.main(['-c', '"Hello\\n"'], stdin: RT::FakeIO.new, stdout: out, stderr: RT::FakeIO.new)
    RT.eq "Hello\n", out.written
  end

  RT.test 'what rhci cannot do exactly is refused explicitly (exit 4)' do
    err = RT::FakeIO.new
    RT.eq 4, Rhci::CLI.main(['-c', '1.5 :: Float'], stdin: RT::FakeIO.new, stdout: RT::FakeIO.new, stderr: err)
    RT.ok err.written.start_with?('unsupported: '), err.written
  end

  RT.test 'files given to the REPL are not silently ignored' do
    err = RT::FakeIO.new
    RT.eq 0, Rhci::CLI.main(['Foo.hs'], stdin: RT::FakeIO.new(":q\n"), stdout: RT::FakeIO.new, stderr: err)
    RT.eq "can't find file: Foo.hs\nFailed, no modules loaded.\n", err.written
  end
end
