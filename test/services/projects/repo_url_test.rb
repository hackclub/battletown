require "test_helper"

class Projects::RepoUrlTest < ActiveSupport::TestCase
  test "different spellings of one repo normalise to the same URL" do
    [ "https://github.com/octo/cat", "http://github.com/octo/cat", "HTTPS://GITHUB.COM/Octo/Cat", "https://www.github.com/octo/cat",
      "https://github.com/octo/cat/", "https://github.com/octo/cat.git", "https://github.com/octo/cat.git/", "  https://github.com/octo/cat\n",
      "http://www.GitHub.com/OCTO/cat.git//" ].each do |spelling|
      assert_equal "https://github.com/octo/cat", Projects::RepoUrl.normalize(spelling), spelling
    end
  end

  test "anything that is not a repository URL is nil" do
    [ nil, "", "   ", "github.com/octo/cat", "https://gitlab.com/octo", "https://github.com/octo", "https://github.com/octo/",
      "https://github.com/octo/cat/issues", "https://github.com/octo/cat/tree/main", "https://github.com/octo/cat?tab=readme",
      "https://github.com/octo/cat#readme", "git@github.com:octo/cat.git", "ssh://git@github.com/octo/cat.git",
      "https://evil.example/https://github.com/octo/cat", "https://github.com/octo/..",
      "https://github.com/octo/cat dog", "https://user@github.com/octo/cat", "https://github.com:8080/octo/cat",
      "https://github.com/#{'a' * 300}/cat" ].each do |bad|
      assert_nil Projects::RepoUrl.normalize(bad), bad.inspect
    end
  end

  test "a repository on another git host is accepted, tidied, and not a GitHub one" do
    {
      "https://gitlab.com/octo/cat" => "https://gitlab.com/octo/cat",
      "HTTPS://GitLab.com/Octo/Sub/Cat.git/" => "https://gitlab.com/Octo/Sub/Cat",
      "https://codeberg.org/octo/cat" => "https://codeberg.org/octo/cat",
      "https://bitbucket.org/octo/cat/" => "https://bitbucket.org/octo/cat",
      "https://git.sr.ht/~octo/cat" => "https://git.sr.ht/~octo/cat",
      "https://git.example.org/team/group/sub/cat.git" => "https://git.example.org/team/group/sub/cat"
    }.each do |given, canonical|
      assert_equal canonical, Projects::RepoUrl.normalize(given), given
      assert_not Projects::RepoUrl.github?(given), given
    end
    assert Projects::RepoUrl.github?("http://www.GitHub.com/Octo/Cat.git")
    assert_equal "GitHub", Projects::RepoUrl.label("https://github.com/octo/cat")
    assert_equal "Code", Projects::RepoUrl.label("https://gitlab.com/octo/cat")
  end

  test "garbage and unsafe links are nil on any host" do
    [ "https://gitlab.com", "https://gitlab.com/", "https://gitlab.com/octo", "http://gitlab.com/octo/cat", "gitlab.com/octo/cat", "ssh://git@gitlab.com/octo/cat",
      "git@gitlab.com:octo/cat.git", "https://user:pass@gitlab.com/octo/cat", "https://gitlab.com:8443/octo/cat", "https://gitlab.com/octo/cat?tab=1",
      "https://gitlab.com/octo/cat#readme", "https://localhost/octo/cat", "https://intranet/octo/cat", "https://127.0.0.1/octo/cat", "https://10.0.0.1/octo/cat",
      "https://gitlab.com/octo/-/tree/main", "https://gitlab.com/octo/cat dog", "https://gitlab.com/a/b/c/d/e/f/g", "https://gitlab.com/octo/..",
      "https://gist.github.com/octo/cat", "https://github.com/octo/cat/issues", "not a link", "javascript:alert(1)" ].each do |bad|
      assert_nil Projects::RepoUrl.normalize(bad), bad.inspect
    end
  end

  test "same? is true only for the same repo and never for two blanks" do
    assert Projects::RepoUrl.same?("https://github.com/Octo/Cat.git", "http://www.github.com/octo/cat/")
    assert_not Projects::RepoUrl.same?("https://github.com/octo/cat", "https://github.com/octo/cats")
    assert_not Projects::RepoUrl.same?("https://github.com/octo/cat", "https://github.com/other/cat")
    assert_not Projects::RepoUrl.same?(nil, nil)
    assert_not Projects::RepoUrl.same?("nope", "nope")
  end
end
