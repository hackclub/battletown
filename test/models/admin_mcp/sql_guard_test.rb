require "test_helper"

# The text checks of query_sql (AdminMcp::SqlGuard), ported from Save Point's.
class AdminMcp::SqlGuardTest < ActiveSupport::TestCase
  SCHEMAS = %w[public insights insights_private pg_catalog information_schema].freeze
  SCHEMA_MESSAGE = "Only the insights schema is readable here, not public."

  def refusal(sql) = assert_raises(AdminMcp::SqlGuard::Refused) { AdminMcp::SqlGuard.check(sql, schemas: SCHEMAS) }

  test "a plain read of the views passes, trailing semicolons trimmed" do
    assert_equal "select count(*) from ships", AdminMcp::SqlGuard.check("select count(*) from ships;", schemas: SCHEMAS)
    assert_equal "with n as (select 1) select * from n", AdminMcp::SqlGuard.check("with n as (select 1) select * from n", schemas: SCHEMAS)
    assert_equal "select 'pg_read_file' as name", AdminMcp::SqlGuard.check("select 'pg_read_file' as name", schemas: SCHEMAS), "a name inside a string is text"
  end

  test "the private insights schema and the app's tables are refused" do
    assert_match(/not insights_private/, refusal("select * from insights_private.people").message)
    assert_equal SCHEMA_MESSAGE, refusal("select * from public.users").message
    assert_equal SCHEMA_MESSAGE, refusal('select * from "public"."users"').message
  end

  test "the whole to_xml function family is refused" do
    %w[query_to_xmlschema table_to_xmlschema cursor_to_xmlschema schema_to_xmlschema database_to_xmlschema query_to_xml_and_xmlschema
       table_to_xml_and_xmlschema some_new_to_xml_thing].each do |name|
      assert_match(/#{name}\(\) is not allowed/, refusal("select #{name}('select 1', true, false, '')").message)
    end
  end

  test "a comment ended by a carriage return or a line feed does not hide the query after it" do
    assert_equal SCHEMA_MESSAGE, refusal("select 1 as a --\r, (select count(*) from public.users) as b").message
    assert_equal SCHEMA_MESSAGE, refusal("select 1 as a --\n, (select count(*) from public.users) as b").message
    assert_match(/pg_read_file/, refusal("select 1 --\r\n, pg_read_file('/x')").message)
    assert_match(/pg_read_file/, refusal("select 1 -- note\r\r\n, pg_read_file('/x')").message)
  end

  test "a harmless comment still passes" do
    assert_equal "select 1 -- a note", AdminMcp::SqlGuard.check("select 1 -- a note\n", schemas: SCHEMAS)
    assert_equal "select 1 -- a note\r\n, 2", AdminMcp::SqlGuard.check("select 1 -- a note\r\n, 2", schemas: SCHEMAS)
  end

  test "writes, second statements, catalogs and dangerous functions are refused" do
    {
      "update insights.orders set coins = 0" => /Only one SELECT/,
      "delete from users" => /Only one SELECT/,
      "select 1; select 2" => /one statement/,
      "select * from information_schema.columns" => /information_schema/,
      "select * from pg_catalog.pg_roles" => /pg_catalog/,
      "select * from pg_user" => /pg_user/,
      "select pg_read_file('/etc/passwd')" => /pg_read_file/,
      "select current_setting('data_directory')" => /current_setting\(\)/,
      "select set_config('transaction_read_only', 'off', true)" => /set_config\(\)/,
      "select lo_import('/etc/passwd')" => /lo_import\(\)/,
      "select * from dblink('dbname=x', 'select 1') as t(a int)" => /dblink\(\)/,
      "select U&'\\0070ublic'" => /Unicode escapes/,
      "set search_path = public" => /Only one SELECT/,
      "explain select 1" => /Only one SELECT/,
      "select * from ships -- the rest is hidden\n; drop table users" => /one statement/,
      "select 1 /* unclosed" => /unclosed comment/,
      "" => /Send one SELECT/
    }.each { |sql, message| assert_match message, refusal(sql).message, sql }
  end
end
