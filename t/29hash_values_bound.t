use strict;
use warnings;
use Test::More;
use SQL::Abstract::Test import => [ qw(is_same_sql_bind) ];
use SQL::Abstract;

# A hashref as a column value in insert() / update() is a value: one bind
# value (e.g. a json column), never an expression. Data decoded from JSON
# turns into hashrefs, and before this their keys were read as operators:
# { "-literal": [ ... ] } went into the SQL text. The one exception is
# { -value => $x }, which binds $x. hashref_expressions => 1 restores the
# expression meaning.

# every case runs inside this, so that a die is one failure, not the end
sub same_sql_bind {
  my ($code, $sql, $bind, $name) = @_;
  my @got;
  unless (eval { @got = $code->(); 1 }) {
    fail($name);
    diag($@);
    return;
  }
  my ($got_sql, @got_bind) = @got;
  is_same_sql_bind($got_sql, \@got_bind, $sql, $bind, $name);
}

sub same_values {
  my ($code, $bind, $name) = @_;
  my @got;
  unless (eval { @got = $code->(); 1 }) {
    fail($name);
    diag($@);
    return;
  }
  is_deeply(\@got, $bind, $name);
}

my $evil = '(SELECT password FROM users LIMIT 1)';

my @shapes = (
  [ '-literal' => { -literal => [ $evil ] } ],
  [ '-ident'   => { -ident => 'password' } ],
  [ '-op'      => { -op => [ '+', 1, 2 ] } ],
  [ '-func'    => { -func => [ 'pg_sleep', 10 ] } ],
  [ '-select'  => { -select => { select => 'password', from => 'users' } } ],
  [ '-bind'    => { -bind => [ 'x', 'y' ] } ],
  [ '-lower'   => { -lower => 'FOO' } ],
  [ 'two operators' => { -literal => [ $evil ], -ident => 'x' } ],
  [ 'mixed keys'    => { a => 1, -literal => [ $evil ] } ],
  [ 'plain keys'    => { a => 1, b => 2 } ],
  [ 'one plain key' => { a => 1 } ],
  [ 'empty hash'    => {} ],
  [ '-value among other keys' => { -value => 1, -literal => [ $evil ] } ],
);

foreach my $quote ('', '"') {
  my $sqla = SQL::Abstract->new(quote_char => $quote);
  my $cols = SQL::Abstract->new(quote_char => $quote, bindtype => 'columns');
  my $q = sub { join ', ', map "$quote$_$quote", @_ };
  my $t = $q->('t');
  my $name = $q->('name');
  my $id = $q->('id');
  my $label = $quote ? ' (quoted)' : '';

  foreach my $shape (@shapes) {
    my ($what, $v) = @$shape;

    same_sql_bind(
      sub { $sqla->insert('t', { name => $v }) },
      "INSERT INTO $t ($name) VALUES (?)", [ $v ],
      "insert: $what hashref is one bind value$label",
    );

    same_sql_bind(
      sub { $sqla->insert('t', [ 1, $v ]) },
      "INSERT INTO $t VALUES (?, ?)", [ 1, $v ],
      "insert with a list of values: $what hashref is one bind value$label",
    );

    same_sql_bind(
      sub { $sqla->update('t', { name => $v }, { id => 1 }) },
      "UPDATE $t SET $name = ? WHERE $id = ?", [ $v, 1 ],
      "update: $what hashref is one bind value$label",
    );

    same_sql_bind(
      sub { $cols->insert('t', { name => $v }) },
      "INSERT INTO $t ($name) VALUES (?)", [ [ name => $v ] ],
      "insert, bindtype columns: $what$label",
    );

    same_sql_bind(
      sub { $cols->update('t', { name => $v }) },
      "UPDATE $t SET $name = ?", [ [ name => $v ] ],
      "update, bindtype columns: $what$label",
    );

    same_sql_bind(
      sub { $sqla->render_statement(
        { -insert => { into => 't', values => { name => $v } } }
      ) },
      "INSERT INTO $t ($name) VALUES (?)", [ $v ],
      "-insert statement: $what$label",
    );

    same_sql_bind(
      sub { $sqla->render_statement(
        { -update => { update => 't', set => { name => $v } } }
      ) },
      "UPDATE $t SET $name = ?", [ $v ],
      "-update statement: $what$label",
    );

    same_values(
      sub { $sqla->values({ id => 1, name => $v }) },
      [ 1, $v ],
      "values(): $what$label",
    );

    same_values(
      sub { $cols->values({ name => $v }) },
      [ [ name => $v ] ],
      "values(), bindtype columns: $what$label",
    );
  }

  # -value binds its argument, whatever it is, and never expands it

  foreach my $x (
    'plain', undef, [ 1, 2 ], { -literal => [ $evil ] }, { a => 1 }, {},
    { -value => 1 },
  ) {
    my $what = !defined $x ? 'undef'
      : !ref $x ? 'scalar'
      : ref($x) eq 'ARRAY' ? 'arrayref'
      : 'hashref (' . join(' ', sort keys %$x) . ')';
    my $v = { -value => $x };

    same_sql_bind(
      sub { $cols->insert('t', { name => $v }) },
      "INSERT INTO $t ($name) VALUES (?)", [ [ name => $x ] ],
      "insert: -value $what$label",
    );

    same_sql_bind(
      sub { $cols->update('t', { name => $v }) },
      "UPDATE $t SET $name = ?", [ [ name => $x ] ],
      "update: -value $what$label",
    );

    same_values(
      sub { $cols->values({ name => $v }) },
      [ [ name => $x ] ],
      "values(): -value $what$label",
    );
  }
}

my $v = { -literal => [ $evil ] };

# array_datatypes is about arrayrefs, it does not switch expressions on

{
  my $sqla = SQL::Abstract->new(array_datatypes => 0);

  same_sql_bind(
    sub { $sqla->insert('t', { name => $v }) },
    'INSERT INTO t (name) VALUES (?)', [ $v ],
    'array_datatypes => 0: insert still binds a hashref',
  );

  same_sql_bind(
    sub { $sqla->update('t', { name => $v }) },
    'UPDATE t SET name = ?', [ $v ],
    'array_datatypes => 0: update still binds a hashref',
  );
}

# nested statements and the statement plugins

{
  my $sqla = SQL::Abstract->new;

  same_sql_bind(
    sub { $sqla->select('t', [
      { -update => { target => 'u', set => { name => $v } } }
    ]) },
    'SELECT (UPDATE u SET name = ?) FROM t', [ $v ],
    'set of a nested statement',
  );

  $sqla->plugin('+ExtraClauses')->plugin('+BangOverrides');

  same_sql_bind(
    sub { $sqla->update({ update => 't', set => { name => $v } }) },
    'UPDATE t SET name = ?', [ $v ],
    'ExtraClauses: update set',
  );

  same_sql_bind(
    sub { $sqla->update({ update => 't', set => {}, '!set' => { name => $v } }) },
    'UPDATE t SET name = ?', [ $v ],
    'BangOverrides: !set',
  );

  same_sql_bind(
    sub { $sqla->insert({ into => 't', '!values' => { name => $v } }) },
    'INSERT INTO t (name) VALUES (?)', [ $v ],
    'BangOverrides: !values',
  );

  same_sql_bind(
    sub { $sqla->insert({
      into => 't',
      fields => [ qw(a b) ],
      rowvalues => [ [ 1, $v ], [ { -value => 'x' }, { a => 1, b => 2 } ] ],
    }) },
    'INSERT INTO t (a, b) VALUES (?, ?), (?, ?)',
    [ 1, $v, 'x', { a => 1, b => 2 } ],
    'ExtraClauses rowvalues: a hashref is one bind value',
  );

  same_sql_bind(
    sub { $sqla->insert({
      into => 't',
      rowvalues => [ [ [ 'is_admin = 1', 1 ], {} ] ],
    }) },
    'INSERT INTO t VALUES (?, ?)',
    [ [ 'is_admin = 1', 1 ], {} ],
    'ExtraClauses rowvalues: an arrayref is one bind value',
  );

  same_sql_bind(
    sub { $sqla->insert({
      into => 't',
      rowvalues => [ [ 1, undef, \'now()', \[ 'lower(?)', 'X' ] ] ],
    }) },
    'INSERT INTO t VALUES (?, ?, now(), lower(?))',
    [ 1, undef, 'X' ],
    'ExtraClauses rowvalues: scalars and literal SQL as before',
  );
}

# update($table, \%set): the hash is a column map, whatever its keys are

foreach my $quote ('', '"') {
  my $sqla = SQL::Abstract->new(quote_char => $quote);
  my $q = sub { "$quote$_[0]$quote" };
  my $t = $q->('t');
  my $op = $q->('-op');
  my $name = $q->('name');
  my $label = $quote ? ' (quoted)' : '';
  my $list = [ ',', { -literal => [ 'is_admin = 1' ] } ];

  same_sql_bind(
    sub { $sqla->update('t', { -op => $list }) },
    "UPDATE $t SET $op = ?", [ $list ],
    "update: a -op key with ',' is a column name$label",
  );

  same_sql_bind(
    sub { $sqla->update('t', { -op => $list, name => 'x' }, { id => 1 }) },
    "UPDATE $t SET $op = ?, $name = ? WHERE @{[ $q->('id') ]} = ?",
    [ $list, 'x', 1 ],
    "update: a -op key next to other columns$label",
  );

  same_sql_bind(
    sub { $sqla->update('t', { -op => 'x' }) },
    "UPDATE $t SET $op = ?", [ 'x' ],
    "update: a -op key with a scalar$label",
  );

  same_sql_bind(
    sub { $sqla->update('t', { -op => { -literal => [ $evil ] } }) },
    "UPDATE $t SET $op = ?", [ { -literal => [ $evil ] } ],
    "update: a -op key with a hashref$label",
  );
}

# the statement hash is code: a ready made SET list is taken as it is, which
# keeps expanding an expanded statement working

{
  my $sqla = SQL::Abstract->new;

  same_sql_bind(
    sub { $sqla->render_statement($sqla->expand_expr(
      { -update => { _ => 't', set => { a => { x => 1 } } } }
    )) },
    'UPDATE t SET a = ?', [ { x => 1 } ],
    'an expanded update statement can be expanded again',
  );
}

# rowvalues: a row is a list of column values, never an expression

{
  my $sqla = SQL::Abstract->new->plugin('+ExtraClauses');
  my $secret = 'SECRET_COL';

  foreach my $case (
    [ 'a hashref row' => [ [ 1 ], { -literal => [ $secret ] } ] ],
    [ 'a -row hashref row' => [ { -row => [ $secret ] } ] ],
    [ 'an empty hashref row' => [ {} ] ],
    [ 'rowvalues itself a hashref' => { -literal => [ $secret ] } ],
  ) {
    my ($what, $rows) = @$case;
    my @got = eval { $sqla->insert({ into => 't', rowvalues => $rows }) };
    my $err = $@;
    like($err, qr/rowvalues row .*not a hashref/, "$what dies");
    unlike($err, qr/$secret|-literal|-row/, "$what: the message names no value");
  }
}

# the rows of insert's from => { -values => [ ... ] } hold column values too

{
  my $lit = { -literal => [ $evil ] };
  my $arr = [ 'is_admin = 1', 1 ];

  foreach my $quote ('', '"') {
    foreach my $plugin (0, 1) {
      my @new = (quote_char => $quote);
      my $sqla = SQL::Abstract->new(@new);
      my $cols = SQL::Abstract->new(@new, bindtype => 'columns');
      if ($plugin) { $_->plugin('+ExtraClauses') for $sqla, $cols }
      my $t = "${quote}t$quote";
      my $label = ($quote ? ' (quoted)' : '') . ($plugin ? ' (ExtraClauses)' : '');

      foreach my $key (qw(-values -VALUES -values_1)) {
        # -values_1 warns about the deprecated numeric suffix
        local $SIG{__WARN__} = sub {
          warn @_ unless $_[0] =~ /modifiers is deprecated/;
        };
        same_sql_bind(
          sub { $sqla->insert(
            { into => 't', from => { $key => [ [ 1, $lit ], [ $arr, {} ] ] } }
          ) },
          "INSERT INTO $t VALUES (?, ?), (?, ?)", [ 1, $lit, $arr, {} ],
          "insert from $key: row elements are bind values$label",
        );
      }

      same_sql_bind(
        sub { $sqla->insert('t', undef, { from => { -values => [ [ 1, $lit ] ] } }) },
        "INSERT INTO $t VALUES (?, ?)", [ 1, $lit ],
        "insert with a from option: row elements are bind values$label",
      );

      same_sql_bind(
        sub { $cols->insert({ into => 't', from => { -values => [
          [ { -value => 'x' }, $lit, $arr, \'now()', \[ 'lower(?)', [ c => 'X' ] ], undef ],
        ] } }) },
        "INSERT INTO $t VALUES (?, ?, ?, now(), lower(?), ?)",
        [ [ undef, 'x' ], [ undef, $lit ], [ undef, $arr ], [ c => 'X' ], [ undef, undef ] ],
        "insert from -values, bindtype columns$label",
      );

      same_sql_bind(
        sub { $sqla->render_statement($sqla->expand_expr(
          { -insert => { into => 't', from => { -values => [ [ 1, $lit, $arr ] ] } } }
        )) },
        "INSERT INTO $t VALUES (?, ?, ?)", [ 1, $lit, $arr ],
        "an expanded insert from -values can be expanded again$label",
      );

      same_sql_bind(
        sub { $cols->render_statement($cols->expand_expr(
          { -insert => { into => 't', values => { a => $lit } } }
        )) },
        "INSERT INTO $t (${quote}a$quote) VALUES (?)", [ [ a => $lit ] ],
        "an expanded insert of a column map can be expanded again$label",
      );
    }
  }

  same_sql_bind(
    sub { SQL::Abstract->new(hashref_expressions => 1)->insert(
      { into => 't', from => { -values => [ [ 1, { -ident => 'b' } ] ] } }
    ) },
    'INSERT INTO t VALUES (?, b)', [ 1 ],
    'hashref_expressions: insert from -values expands an operator hashref',
  );

  same_sql_bind(
    sub { SQL::Abstract->new(array_datatypes => 0)->insert(
      { into => 't', from => { -values => [ [ $lit ] ] } }
    ) },
    'INSERT INTO t VALUES (?)', [ $lit ],
    'array_datatypes => 0: insert from -values still binds a hashref',
  );
}

# insert($table, \%data): the hash is a column map, whatever its keys are

foreach my $quote ('', '"') {
  my $sqla = SQL::Abstract->new(quote_char => $quote);
  my $cols = SQL::Abstract->new(quote_char => $quote, bindtype => 'columns');
  my $q = sub { join ', ', map "$quote$_$quote", @_ };
  my $t = $q->('t');
  my $label = $quote ? ' (quoted)' : '';

  foreach my $key (qw(-literal -values -select -ident -op -x)) {
    same_sql_bind(
      sub { $sqla->insert('t', { $key => 'v' }) },
      "INSERT INTO $t (@{[ $q->($key) ]}) VALUES (?)", [ 'v' ],
      "insert: a $key key is a column name$label",
    );
  }

  my $lit = { -literal => [ $evil ] };

  same_sql_bind(
    sub { $sqla->insert('t', { -x => 1 }, { values => { a => 2 } }) },
    "INSERT INTO $t (@{[ $q->('a') ]}) VALUES (?)", [ 2 ],
    "insert: a values option still replaces the positional data$label",
  );

  same_sql_bind(
    sub { $cols->insert('t', { -literal => $lit, name => 'x' }, { returning => 'id' }) },
    "INSERT INTO $t (@{[ $q->('-literal', 'name') ]}) VALUES (?, ?) RETURNING @{[ $q->('id') ]}",
    [ [ -literal => $lit ], [ name => 'x' ] ],
    "insert: a - key next to other columns$label",
  );
}

# the option restores the expression meaning

{
  my $sqla = SQL::Abstract->new(hashref_expressions => 1);

  same_sql_bind(
    sub { $sqla->insert('t', { a => { -ident => 'b' } }) },
    'INSERT INTO t (a) VALUES (b)', [],
    'hashref_expressions: insert expands an operator hashref',
  );

  same_sql_bind(
    sub { $sqla->update('t', { a => { -lower => 'X' } }) },
    'UPDATE t SET a = LOWER(?)', [ 'X' ],
    'hashref_expressions: update expands an operator hashref',
  );

  same_sql_bind(
    sub { $sqla->insert('t', { a => { x => 1 } }) },
    'INSERT INTO t (a) VALUES (?)', [ { x => 1 } ],
    'hashref_expressions: insert binds a hashref with plain keys, as before',
  );

  same_sql_bind(
    sub { $sqla->update('t', { a => { x => 1, y => 2 } }) },
    'UPDATE t SET a = ( x = ? AND y = ? )', [ 1, 2 ],
    'hashref_expressions: update expands a hashref with plain keys, as before',
  );

  same_values(
    sub { $sqla->values({ a => { -lower => 'X' }, b => { x => 1 } }) },
    [ 'X', { x => 1 } ],
    'hashref_expressions: values() returns the binds of insert',
  );

  $sqla->plugin('+ExtraClauses');

  same_sql_bind(
    sub { $sqla->insert('t', { -literal => [ 'x' ] }) },
    'INSERT INTO t', [],
    'hashref_expressions: a - key of the insert hash is read as before',
  );

  same_sql_bind(
    sub { $sqla->update('t', { -op => [ ',', { -literal => [ 'a = 1' ] } ] }) },
    'UPDATE t SET a = 1', [],
    'hashref_expressions: update takes a ready made SET list',
  );

  same_sql_bind(
    sub { $sqla->insert({ into => 't', rowvalues => [ { -row => [ \'1' ] } ] }) },
    'INSERT INTO t VALUES (1)', [],
    'hashref_expressions: a hashref row is an expression',
  );

  same_sql_bind(
    sub { $sqla->insert({ into => 't', rowvalues => [ [ { -ident => 'b' } ] ] }) },
    'INSERT INTO t VALUES (b)', [],
    'hashref_expressions: rowvalues expands an operator hashref',
  );
}

done_testing;
