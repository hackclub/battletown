class PagesController < ApplicationController
  # The docs. /docs is the first page; /docs/<slug> the others (the routes only match known slugs).
  def docs
    @page = DocsHelper::PAGES.find { |page| page.slug == (params[:page] || "start") }
  end
end
