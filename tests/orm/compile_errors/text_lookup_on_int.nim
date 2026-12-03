# expect: lookup `icontains` needs a CharField, TextField or FileField
import fastnim/orm
model User:
  age:
    IntegerField()
discard User.objects.filter(age.icontains = "1")
