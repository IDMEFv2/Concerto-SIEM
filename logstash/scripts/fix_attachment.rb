def register(params)
end

def filter(event)
  value = event.get('Attachment')

  return [event] if value.nil?

  first_item = value['0'] || value[0]
  event.set('Attachment', [first_item])

  [event]
end
